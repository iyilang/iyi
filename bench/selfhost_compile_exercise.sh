#!/usr/bin/env bash
# Proves that the self-host compiler (iyi-compile-native, src/compiler/tools/compile_native.iyi) compiles whole
# programs end to end through its typed pipeline, with no prelude, and that each runs as the shipped compiler's build
# with --prelude=empty runs:
#   1. Loader and parser (compiler/loader, compiler/syntax)
#   2. Declarations and body typing (compiler/compiler typed_declare, compiler/semantic)
#   3. Typed lowering and the IR verifier (compiler/lower, compiler/ir)
#   4. The native back end and linker for the host's own target (compiler/native)
#
# Compares execution exit codes and stdout, the executables' dependency floor and the refusals against the shipped
# compiler across the compile fixtures.
#
# Its mutation proofs are three gates': this one makes the first third, bench/selfhost_compile_2_exercise.sh and
# bench/selfhost_compile_3_exercise.sh the others (bench/lib/mutation.sh deals each proof to a part by its label); each compiles
# and compares every fixture. As one gate it did not fit a CI job: run 51317740171's Windows shard 7 ended it after 11,657 s
# with 172 proofs made. As two, with 600 proofs, a half took 9,864 s on Windows (run 51702480524). MUTATION_PART=1/1 makes them
# all.
#
#   bash bench/selfhost_compile_exercise.sh
#
set -u
export MUTATION_PART="${MUTATION_PART:-1/3}"
status=0
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
REPO_NATIVE="$(native_path "$REPO")" || exit 1
IYI="${IYI_COMPILER:-$REPO/bin/iyi}"
TOOL_SRC="$REPO/src/compiler/tools/compile_native.iyi"
COMPILER_SRC="$REPO/src/compiler/compiler.iyi"
LOADER_SRC="$REPO/src/compiler/loader.iyi"
HANDLERS_SRC="$REPO/src/compiler/exception_handlers.iyi"
WORK="$(mktemp -d)"
WORK_NATIVE="$(native_path "$WORK")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
COMPILE="$WORK/compile_native$EXE"
trap 'rm -rf "$WORK"' EXIT
. "$REPO/bench/lib/bounded_run.sh"
. "$REPO/bench/lib/mutation.sh"
exec 9>&1

# The native back end builds for the host's own target, so every executable runs here.
case "$HOST_ID" in
  darwin-arm64) PORT_TARGET=aarch64-apple-darwin ;;
  linux-x86_64) PORT_TARGET=x86_64-unknown-linux-gnu ;;
  windows-x86_64) PORT_TARGET=x86_64-pc-windows-msvc ;;
  *) echo "FAIL: the native back end has no target for $HOST_ID"; exit 1 ;;
esac

# port_compile OUT SOURCE [ARGS...]: the self-host compiler builds SOURCE into OUT for the host's target.
port_compile() {
  "$COMPILE" "$2" -o "$1" --target "$PORT_TARGET" "${@:3}"
}

# Why a check failed, for the line that says so.
set_why() { printf '%s\n' "$*" > "$WORK/why"; }

# The message of the port's refusal in a build log: the tool's last line names the phase, and a refusal made before
# the phases (rescue, ensure) is the hosted form's Error line.
port_message() {
  local line
  line=$(grep '^iyi-compile-native: ' "$1" | tail -n 1)
  if [ -n "$line" ]; then
    line="${line#iyi-compile-native: }"
    line="${line#*: }"
    # The port says where it read the macro code; what follows is hosted's sentence.
    printf '%s\n' "${line#macro control expansion: }"
    return
  fi
  line=$(grep -m1 '^Error: ' "$1" || true)
  printf '%s\n' "${line#Error: }"
}

# The message of the shipped compiler's refusal: its first Error line.
hosted_message() {
  local line
  line=$(grep -m1 '^Error: ' "$1" || true)
  printf '%s\n' "${line#Error: }"
}

build_tool() {
  "$IYI" build -o "$WORK_NATIVE/compile_native$EXE" "$(native_path "$TOOL_SRC")" > "$WORK/$1.build.log" 2>&1
}

echo "== 1. Building the self-host compiler"
cd "$REPO" || exit 1
if ! build_tool compile_tool || [ ! -x "$COMPILE" ]; then
  cat "$WORK/compile_tool.build.log"
  echo "  ERROR: iyi-compile-native was not built"
  exit 1
fi
echo "  built iyi-compile-native from $TOOL_SRC, for $PORT_TARGET"
# The clean tool is kept aside with the digest of the sources it was built from. A mutation proof rebuilds the tool from
# its mutated source and puts the source back; the clean tool the later checks use is then this copy, when the sources
# are what they were, and is built again from them when they are not.
CLEAN_COMPILE="$WORK/compile_native.clean$EXE"
CLEAN_TREE=""
if cp "$COMPILE" "$CLEAN_COMPILE"; then
  CLEAN_TREE="$(mutation_tree_digest "$REPO/src")"
fi

echo
echo "== 2. Whole program execution parity: pure iyi compiler vs shipped compiler"
# compile_raise.iyi is not a parity fixture. It tests exception lowering (rescue,
# ensure, the raise runtime) under an empty prelude, a mode the port no longer has;
# exception lowering is retired in the port, which refuses rescue and ensure by name
# (section 5). Under the default prelude the oracle refuses it for another reason:
# it redefines Pointer(T)#[], a prelude method.
FIXTURES=(
  "bench/fixtures/compile_exit.iyi"
  "bench/fixtures/compile_arith.iyi"
  "bench/fixtures/compile_control.iyi"
  "bench/fixtures/compile_loop.iyi"
  "bench/fixtures/compile_struct.iyi"
  "bench/fixtures/compile_class.iyi"
  "bench/fixtures/compile_multi_import.iyi"
  "bench/fixtures/compile_diamond.iyi"
  "bench/fixtures/compile_order.iyi"
  "bench/fixtures/compile_require_order.iyi"
  "bench/fixtures/compile_require_order_mark.iyi"
  "bench/fixtures/compile_require_late.iyi"
  "bench/fixtures/compile_require_late_mark.iyi"
  "bench/fixtures/compile_require_macro_if.iyi"
  "bench/fixtures/compile_require_macro_mixed.iyi"
  "bench/fixtures/compile_require_macro_call.iyi"
  "bench/fixtures/compile_require_skip_site.iyi"
  "bench/fixtures/compile_require_skip_site_file.iyi"
  "bench/fixtures/compile_require_cycle.iyi"
  "bench/fixtures/compile_require_glob.iyi"
  "bench/fixtures/compile_require_name.iyi"
  "bench/fixtures/compile_require_dirname.iyi"
  "bench/fixtures/compile_require_header.iyi"
  "bench/fixtures/compile_require_macro_scope.iyi"
  "bench/fixtures/compile_top_level.iyi"
  "bench/fixtures/compile_no_top_level.iyi"
  "bench/fixtures/compile_cross_const.iyi"
  "bench/fixtures/compile_reopen_class.iyi"
  "bench/fixtures/compile_resolve_order.iyi"
  "bench/fixtures/compile_ivar_infer.iyi"
  "bench/fixtures/compile_stdout.iyi"
  "bench/fixtures/compile_declarations_ok.iyi"
  "bench/fixtures/compile_new_magic.iyi"
  "bench/fixtures/compile_generic_include.iyi"
  "bench/fixtures/compile_include_nilable.iyi"
  "bench/fixtures/compile_macro_magic_default.iyi"
  "bench/fixtures/compile_const_type_alias.iyi"
  "bench/fixtures/compile_param_string_name.iyi"
  "bench/fixtures/compile_self_responds_to.iyi"
  "bench/fixtures/compile_forall_unused.iyi"
  "bench/fixtures/compile_ivar_guess_ok.iyi"
  "bench/fixtures/compile_trait_generic_ok.iyi"
  "bench/fixtures/compile_macro_ivar_declared.iyi"
  "bench/fixtures/compile_generic_module_macro.iyi"
  "bench/fixtures/compile_alias_ancestor.iyi"
  "bench/fixtures/compile_macro_cvar_declared.iyi"
  "bench/fixtures/compile_restriction_undefined_soft.iyi"
  "bench/fixtures/compile_static_array_suffix.iyi"
  "bench/fixtures/compile_static_array_signed.iyi"
  "bench/fixtures/compile_static_array_spelled.iyi"
  "bench/fixtures/empty_prelude_surface.iyi"
  "bench/fixtures/compile_pointers.iyi"
  "bench/fixtures/compile_require_body.iyi"
  "bench/fixtures/empty_prelude_float_narrow.iyi"
  "bench/fixtures/empty_prelude_float_narrow_low.iyi"
)

matched=0
total=${#FIXTURES[@]}

for fixture in "${FIXTURES[@]}"; do
  base="$(basename "$fixture" .iyi)"
  iyi_bin="$WORK/iyi_${base}$EXE"
  cr_bin="$WORK/cr_${base}$EXE"

  if ! port_compile "$WORK_NATIVE/iyi_${base}$EXE" "$REPO_NATIVE/$fixture" > "$WORK/compile_iyi_${base}.log" 2>&1; then
    echo "  FAIL: pure iyi compiler failed to compile $fixture"
    cat "$WORK/compile_iyi_${base}.log"
    status=1
    continue
  fi

  if ! "$IYI" build --prelude=empty -o "$WORK_NATIVE/cr_${base}$EXE" "$REPO_NATIVE/$fixture" > "$WORK/compile_cr_${base}.log" 2>&1; then
    echo "  FAIL: shipped compiler failed to compile $fixture"
    cat "$WORK/compile_cr_${base}.log"
    status=1
    continue
  fi

  set +e
  "$iyi_bin" > "$WORK/out_iyi_${base}.txt" 2> "$WORK/err_iyi_${base}.txt"
  iyi_rc=$?
  "$cr_bin" > "$WORK/out_cr_${base}.txt" 2> "$WORK/err_cr_${base}.txt"
  cr_rc=$?
  set -e

  if [ "$iyi_rc" -eq "$cr_rc" ] && cmp -s "$WORK/out_iyi_${base}.txt" "$WORK/out_cr_${base}.txt"; then
    echo "  $fixture: identical execution exit code (rc=$iyi_rc) and stdout"
    matched=$((matched + 1))
  else
    echo "  FAIL: $fixture execution diverged: iyi rc=$iyi_rc, hosted rc=$cr_rc"
    diff -u "$WORK/out_cr_${base}.txt" "$WORK/out_iyi_${base}.txt" || true
    status=1
  fi
done
# The shipped compiler's stdout for compile_stdout is the oracle for the stdout proof.
if ! cp "$WORK/out_cr_compile_stdout.txt" "$WORK/oracle_stdout.txt"; then
  echo "  FAIL: the hosted stdout oracle is unavailable"
  status=1
fi
echo "  Parity summary: $matched/$total compile fixtures match 100% across execution"

echo
echo "== 2b. Module search order: the first search root that holds a module wins"
# Two search roots both hold compile_shadow.iyi. The shipped compiler and the
# pure compiler must both take the first root's module (exit 11, not 22).
# src holds the oracle's empty prelude (src/empty.cr); IYI_PATH replaces its default path.
if [ "$HOST_OS" = windows ]; then path_separator=';'; else path_separator=':'; fi
SEARCH_PATH="$REPO_NATIVE/bench/fixtures/compile_search_roots/a${path_separator}$REPO_NATIVE/bench/fixtures/compile_search_roots/b${path_separator}$REPO_NATIVE/src"
set +e
IYI_PATH="$SEARCH_PATH" "$IYI" build --prelude=empty -o "$WORK_NATIVE/shipped_search$EXE" "$REPO_NATIVE/bench/fixtures/compile_search.iyi" > "$WORK/shipped_search.log" 2>&1
shipped_search_build=$?
IYI_PATH="$SEARCH_PATH" port_compile "$WORK_NATIVE/selfhost_search$EXE" "$REPO_NATIVE/bench/fixtures/compile_search.iyi" > "$WORK/selfhost_search.log" 2>&1
selfhost_search_build=$?
"$WORK/shipped_search$EXE" > /dev/null 2>&1
shipped_search_rc=$?
"$WORK/selfhost_search$EXE" > /dev/null 2>&1
selfhost_search_rc=$?
set -e
if [ "$shipped_search_build" -eq 0 ] && [ "$selfhost_search_build" -eq 0 ] && \
   [ "$shipped_search_rc" -eq 11 ] && [ "$selfhost_search_rc" -eq 11 ]; then
  echo "  compile_search.iyi: both compilers take the first search root (rc=11)"
else
  echo "  FAIL: search order diverged: shipped build=$shipped_search_build rc=$shipped_search_rc, pure build=$selfhost_search_build rc=$selfhost_search_rc (expected 11)"
  status=1
fi

echo
echo "== 2c. One file under a relative and an absolute spelling is loaded once"
# Built from the checkout by its relative path, compile_cwd_spelling imports its module through an absolute IYI_PATH
# entry and then requires it by a relative path. Hosted keys a loaded file by File.expand_path, the name joined to the
# working directory, so the module's code runs once (MZ); a loader keying the name as written loads it twice.
CWD_SPELLING_PATH="$REPO_NATIVE/bench/fixtures/compile_cwd_spelling${path_separator}$REPO_NATIVE/src"
# Builds compile_cwd_spelling with the pure compiler from the checkout, runs it, and requires its stdout to equal the
# shipped compiler's ($WORK/out_cr_cwd_spelling.txt).
check_cwd_spelling_run() {
  local run_rc=0
  rm -f "$WORK/iyi_cwd_spelling$EXE"
  if ! (cd "$REPO" && IYI_PATH="$CWD_SPELLING_PATH" port_compile "$WORK_NATIVE/iyi_cwd_spelling$EXE" bench/fixtures/compile_cwd_spelling.iyi) > "$WORK/iyi_cwd_spelling.log" 2>&1; then
    echo "INVALID: compile_cwd_spelling did not compile" >&2
    cat "$WORK/iyi_cwd_spelling.log" >&2
    return 2
  fi
  "$WORK/iyi_cwd_spelling$EXE" > "$WORK/out_iyi_cwd_spelling.txt" 2> /dev/null || run_rc=$?
  if [ "$run_rc" -ge 128 ]; then echo "INVALID: compile_cwd_spelling crashed (rc=$run_rc)" >&2; return 2; fi
  [ "$run_rc" -eq 0 ] && cmp -s "$WORK/out_iyi_cwd_spelling.txt" "$WORK/out_cr_cwd_spelling.txt" && return 0
  printf '%s\n' "compile_cwd_spelling printed $(cat "$WORK/out_iyi_cwd_spelling.txt") (rc=$run_rc), the shipped compiler's build $(cat "$WORK/out_cr_cwd_spelling.txt")" > "$WORK/why"
  return 1
}
set +e
(cd "$REPO" && IYI_PATH="$CWD_SPELLING_PATH" "$IYI" build --prelude=empty -o "$WORK_NATIVE/cr_cwd_spelling$EXE" bench/fixtures/compile_cwd_spelling.iyi) > "$WORK/cr_cwd_spelling.log" 2>&1
shipped_cwd_build=$?
"$WORK/cr_cwd_spelling$EXE" > "$WORK/out_cr_cwd_spelling.txt" 2> /dev/null
shipped_cwd_rc=$?
set -e
if [ "$shipped_cwd_build" -eq 0 ] && [ "$shipped_cwd_rc" -eq 0 ] && check_cwd_spelling_run; then
  echo "  compile_cwd_spelling.iyi: identical stdout ($(cat "$WORK/out_cr_cwd_spelling.txt")) from a relative root"
else
  echo "  FAIL: compile_cwd_spelling diverged: shipped build=$shipped_cwd_build rc=$shipped_cwd_rc; $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_cwd_spelling.log"
  status=1
fi
rm -f "$WORK/why"

echo
echo "== 2d. An entry above the working directory, and a glob through a missing directory"
# Built from the directory next to the entry's own with the path `../sub/main.iyi`, compile_require_up reads a file above the
# working directory (`./a`) and one in a third directory (`../shared/s`, which requires `./b`). The declarations pass reads each
# require where the loader found it; normalising the written names from the working directory names other files.
UP_DIR="$REPO/bench/fixtures/compile_require_up/shared"
# Builds compile_require_up with the pure compiler, runs it, and requires its stdout to equal the shipped compiler's
# ($WORK/out_cr_up.txt). 0 when it does; 1 when it is refused or prints otherwise.
check_up_entry_run() {
  local run_rc=0
  rm -f "$WORK/iyi_up$EXE"
  (cd "$UP_DIR" && port_compile "$WORK_NATIVE/iyi_up$EXE" ../sub/main.iyi) > "$WORK/iyi_up.log" 2>&1 || {
    printf '%s\n' "compile_require_up is refused: $(port_message "$WORK/iyi_up.log")" > "$WORK/why"
    return 1
  }
  "$WORK/iyi_up$EXE" > "$WORK/out_iyi_up.txt" 2> /dev/null || run_rc=$?
  [ "$run_rc" -eq 0 ] && cmp -s "$WORK/out_iyi_up.txt" "$WORK/out_cr_up.txt" && return 0
  printf '%s\n' "compile_require_up printed $(cat "$WORK/out_iyi_up.txt") (rc=$run_rc), the shipped compiler's build $(cat "$WORK/out_cr_up.txt")" > "$WORK/why"
  return 1
}
set +e
(cd "$UP_DIR" && "$IYI" build --prelude=empty -o "$WORK_NATIVE/cr_up$EXE" ../sub/main.iyi) > "$WORK/cr_up.log" 2>&1
shipped_up_build=$?
"$WORK/cr_up$EXE" > "$WORK/out_cr_up.txt" 2> /dev/null
shipped_up_rc=$?
set -e
if [ "$shipped_up_build" -eq 0 ] && [ "$shipped_up_rc" -eq 0 ] && check_up_entry_run; then
  echo "  compile_require_up: identical stdout ($(cat "$WORK/out_cr_up.txt")) from ../sub/main.iyi"
else
  echo "  FAIL: compile_require_up diverged: shipped build=$shipped_up_build rc=$shipped_up_rc; $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_up.log"
  status=1
fi
rm -f "$WORK/why"
# `./nodir/../*` names nothing when `nodir` is not there: hosted asks the file system about the path as written, so both
# compilers refuse, though the text collapses to a directory that is. Windows does not answer that way: Win32 collapses
# `nodir\..` in the text before it looks, so the directory exists, hosted builds the program, and the pure compiler is
# held to build it the same (compile_require_glob_dotdot's run prints what the shipped build prints).
# 0 when the pure compiler refuses (exit 1, no executable).
glob_dotdot_refused() {
  local rc=0
  rm -f "$WORK/globdd$EXE"
  port_compile "$WORK_NATIVE/globdd$EXE" "$REPO_NATIVE/bench/fixtures/compile_require_glob_dotdot.iyi" > "$WORK/globdd.log" 2>&1 || rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$WORK/globdd$EXE" ]
}
# 0 when the pure compiler builds the program and it runs as the shipped build runs (same exit code, same stdout).
glob_dotdot_built() {
  local rc=0 port_rc=0 shipped_run_rc=0
  rm -f "$WORK/globdd$EXE"
  port_compile "$WORK_NATIVE/globdd$EXE" "$REPO_NATIVE/bench/fixtures/compile_require_glob_dotdot.iyi" > "$WORK/globdd.log" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] && [ -x "$WORK/globdd$EXE" ] || return 1
  "$WORK/cr_globdd$EXE" > "$WORK/out_cr_globdd.txt" 2> /dev/null || shipped_run_rc=$?
  "$WORK/globdd$EXE" > "$WORK/out_globdd.txt" 2> /dev/null || port_rc=$?
  [ "$port_rc" -eq "$shipped_run_rc" ] && cmp -s "$WORK/out_cr_globdd.txt" "$WORK/out_globdd.txt"
}
shipped_dd_rc=0
"$IYI" build --prelude=empty -o "$WORK_NATIVE/cr_globdd$EXE" "$REPO_NATIVE/bench/fixtures/compile_require_glob_dotdot.iyi" > "$WORK/cr_globdd.log" 2>&1 || shipped_dd_rc=$?
if [ "$HOST_ID" = windows-x86_64 ]; then
  if [ "$shipped_dd_rc" -eq 0 ] && glob_dotdot_built; then
    echo "  compile_require_glob_dotdot: built by both on $HOST_ID (Win32 collapses nodir\\.. before the file system looks), identical stdout ($(cat "$WORK/out_globdd.txt"))"
  else
    echo "  FAIL: compile_require_glob_dotdot: shipped rc=$shipped_dd_rc, pure compiler does not build it as the shipped build runs"
    cat "$WORK/globdd.log"
    status=1
  fi
elif [ "$shipped_dd_rc" -eq 1 ] && glob_dotdot_refused; then
  echo "  compile_require_glob_dotdot: refused by both ($(port_message "$WORK/globdd.log" | cut -c1-60))"
else
  echo "  FAIL: compile_require_glob_dotdot: shipped rc=$shipped_dd_rc, pure compiler refusal rc differs"
  cat "$WORK/globdd.log"
  status=1
fi

echo
echo "== 2e. A file above the working directory with the entry's own name"
# Built from `proj` with the path `main.iyi`, compile_require_main_up requires `../main`, another main.iyi one directory up that
# declares a class of its own. The declarations pass keys each file by its normalised path, and a path that dropped its leading
# `..` made the two files one: the parent's class was missing.
MAIN_UP_DIR="$REPO/bench/fixtures/compile_require_main_up/proj"
check_main_up_run() {
  local run_rc=0
  rm -f "$WORK/iyi_main_up$EXE"
  (cd "$MAIN_UP_DIR" && port_compile "$WORK_NATIVE/iyi_main_up$EXE" main.iyi) > "$WORK/iyi_main_up.log" 2>&1 || {
    printf '%s\n' "compile_require_main_up is refused: $(port_message "$WORK/iyi_main_up.log")" > "$WORK/why"
    return 1
  }
  "$WORK/iyi_main_up$EXE" > "$WORK/out_iyi_main_up.txt" 2> /dev/null || run_rc=$?
  [ "$run_rc" -eq 0 ] && cmp -s "$WORK/out_iyi_main_up.txt" "$WORK/out_cr_main_up.txt" && return 0
  printf '%s\n' "compile_require_main_up printed $(cat "$WORK/out_iyi_main_up.txt") (rc=$run_rc), the shipped compiler's build $(cat "$WORK/out_cr_main_up.txt")" > "$WORK/why"
  return 1
}
set +e
(cd "$MAIN_UP_DIR" && "$IYI" build --prelude=empty -o "$WORK_NATIVE/cr_main_up$EXE" main.iyi) > "$WORK/cr_main_up.log" 2>&1
shipped_main_up_build=$?
"$WORK/cr_main_up$EXE" > "$WORK/out_cr_main_up.txt" 2> /dev/null
shipped_main_up_rc=$?
set -e
if [ "$shipped_main_up_build" -eq 0 ] && [ "$shipped_main_up_rc" -eq 0 ] && check_main_up_run; then
  echo "  compile_require_main_up: identical stdout ($(cat "$WORK/out_cr_main_up.txt")) from proj/main.iyi"
else
  echo "  FAIL: compile_require_main_up diverged: shipped build=$shipped_main_up_build rc=$shipped_main_up_rc; $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_main_up.log"
  status=1
fi
rm -f "$WORK/why"

echo
echo "== 2f. The initialisers run in the hash order of the module paths the imports wrote, wherever the entry is"
# Hosted ranks an imported module's initialiser by the path its first import wrote (`mods/ie`, program.iyi_module_paths).
# compile_init_rank is built from its own directory with the entry written `main.iyi` and imports two of its modules in a
# file the entry requires; compile_init_rank_root imports modules from a search root, by an absolute entry. Ranking a
# module by its file's name relative to the entry's directory (`ie`, and `ic` for a file outside the directory) orders them
# differently.
INIT_RANK_DIR="$REPO/bench/fixtures/compile_init_rank"
INIT_RANK_ROOT_DIR="$REPO/bench/fixtures/compile_init_rank_root"
INIT_RANK_ROOT_PATH="$REPO_NATIVE/bench/fixtures/compile_init_rank_root/lib${path_separator}$REPO_NATIVE/src"
INIT_REQUIRE_DIR="$REPO/bench/fixtures/compile_init_require"
# compile_init_spelling is built from its directory with IYI_PATH=lib (written relative, as the entry's directory is not),
# under two seeds hosted reads: " +1" is 1 (String#to_u64? takes a sign and surrounding whitespace) and 18446744073709551617
# is no UInt64, so 0.
INIT_SPELLING_DIR="$REPO/bench/fixtures/compile_init_spelling"
INIT_SPELLING_PATH="lib${path_separator}$REPO_NATIVE/src"
# compile_path_abs is built with IYI_PATH naming two roots absolute, one inside the other (lib and lib/pkg): its file
# lib/pkg/z.iyi, reached through the entry's directory and through both roots, is one file to hosted and is declared once.
# compile_header_cwd's entry names its project root in its header (`module app/main` in src/app/main.iyi): the imports
# are found from the directory above, from its own directory and from a sibling, whichever way the entry is written.
INIT_ABS_DIR="$REPO/bench/fixtures/compile_path_abs"
INIT_ABS_NATIVE="$REPO_NATIVE/bench/fixtures/compile_path_abs"
INIT_ABS_PATH="$INIT_ABS_NATIVE/lib${path_separator}$INIT_ABS_NATIVE/lib/pkg${path_separator}$REPO_NATIVE/src"
DOT_ROOT_DIR="$REPO/bench/fixtures/compile_init_dot_root"
# The src root is listed first: the shipped compiler on Windows does not find its prelude (`empty`, in src) behind a relative
# root written with a separator (`./lib`, `lib/pkg`), and refuses the build. First or last, the roots rank the same.
DOT_ROOT_PATH="$REPO_NATIVE/src${path_separator}./lib${path_separator}lib/pkg"
HEADER_CWD_DIR="$REPO/bench/fixtures/compile_header_cwd"
# compile_header_forms: entries run from their own directory whose header is written with a byte order mark (bom), with an
# @[Unsafe] mark and a comment above it (guard, built with the prelude, as an @[Unsafe] mark needs one) and with CRLF line
# ends and a blank line above it (crlf): each names its root, found beside a header-less reading, so its import is found.
HEADER_FORMS_DIR="$REPO/bench/fixtures/compile_header_forms"
# The crlf entry is written with CRLF line ends here: the repository keeps *.iyi with LF (.gitattributes), so a checkout has none.
HEADER_CRLF_DIR="$WORK/header_crlf/src/crlf"
mkdir -p "$HEADER_CRLF_DIR"
for crlf_file in main.iyi util.iyi; do
  sed 's/$/\r/' "$HEADER_FORMS_DIR/src/crlf/$crlf_file" > "$HEADER_CRLF_DIR/$crlf_file"
done
# init_rank_shipped TAG CWD ENTRY [IYI_PATH] [SEED]: the shipped build (to $WORK/cr_TAG) and its run (stdout in $WORK/out_cr_TAG.txt).
# 0 when the shipped compiler built it and the program ran, 1 otherwise (the reason in $WORK/why).
init_rank_shipped() {
  local tag=$1 cwd=$2 entry=$3 ipath=${4:-} seed=${5:-} tier=${6:-}
  local build_rc=0 rc=0
  rm -f "$WORK/cr_$tag$EXE"
  if [ -n "$ipath" ]; then
    (cd "$cwd" && IYI_INIT_SEED="$seed" IYI_PATH="$ipath" "$IYI" build $tier --prelude=empty -o "$WORK_NATIVE/cr_$tag$EXE" "$entry") > "$WORK/cr_$tag.log" 2>&1 || build_rc=$?
  else
    (cd "$cwd" && IYI_INIT_SEED="$seed" "$IYI" build $tier --prelude=empty -o "$WORK_NATIVE/cr_$tag$EXE" "$entry") > "$WORK/cr_$tag.log" 2>&1 || build_rc=$?
  fi
  if [ "$build_rc" -ne 0 ]; then
    printf '%s\n' "$tag is refused by the shipped compiler (rc=$build_rc): $(hosted_message "$WORK/cr_$tag.log")" > "$WORK/why"
    return 1
  fi
  "$WORK/cr_$tag$EXE" > "$WORK/out_cr_$tag.txt" 2> /dev/null || rc=$?
  [ "$rc" -eq 0 ] && return 0
  printf '%s\n' "the shipped compiler's build of $tag exited $rc" > "$WORK/why"
  return 1
}
# init_rank_is TAG EXPECTED: 0 when the shipped build of TAG printed EXPECTED (the reason in $WORK/why otherwise).
init_rank_is() {
  local got
  got=$(cat "$WORK/out_cr_$1.txt")
  [ "$got" = "$2" ] && return 0
  printf '%s\n' "$1 printed $got from the shipped compiler's build, expected $2" > "$WORK/why"
  return 1
}
# 0 when the pure compiler builds it and the program prints what the shipped build prints; 1 when it is refused or prints
# otherwise (the reason in $WORK/why).
init_rank_port() {
  local tag=$1 cwd=$2 entry=$3 ipath=${4:-} seed=${5:-} tier=${6:-}
  local run_rc=0
  rm -f "$WORK/iyi_$tag$EXE"
  if [ -n "$ipath" ]; then
    (cd "$cwd" && IYI_INIT_SEED="$seed" IYI_PATH="$ipath" port_compile "$WORK_NATIVE/iyi_$tag$EXE" "$entry" $tier) > "$WORK/iyi_$tag.log" 2>&1 || {
      printf '%s\n' "$tag is refused: $(port_message "$WORK/iyi_$tag.log")" > "$WORK/why"
      return 1
    }
  else
    (cd "$cwd" && IYI_INIT_SEED="$seed" port_compile "$WORK_NATIVE/iyi_$tag$EXE" "$entry" $tier) > "$WORK/iyi_$tag.log" 2>&1 || {
      printf '%s\n' "$tag is refused: $(port_message "$WORK/iyi_$tag.log")" > "$WORK/why"
      return 1
    }
  fi
  "$WORK/iyi_$tag$EXE" > "$WORK/out_iyi_$tag.txt" 2> /dev/null || run_rc=$?
  [ "$run_rc" -eq 0 ] && cmp -s "$WORK/out_iyi_$tag.txt" "$WORK/out_cr_$tag.txt" && return 0
  printf '%s\n' "$tag printed $(cat "$WORK/out_iyi_$tag.txt") (rc=$run_rc), the shipped compiler's build $(cat "$WORK/out_cr_$tag.txt")" > "$WORK/why"
  return 1
}
# header_guard_shipped / header_guard_port: the guard entry built with the prelude by the shipped build and by the pure
# compiler, run from its own directory. 0 when both build and print what the shipped build prints.
header_guard_shipped() {
  local build_rc=0 rc=0
  rm -f "$WORK/cr_header_guard$EXE"
  (cd "$HEADER_FORMS_DIR/src/guard" && IYI_PATH="$REPO_NATIVE/src" "$IYI" build -o "$WORK_NATIVE/cr_header_guard$EXE" main.iyi) > "$WORK/cr_header_guard.log" 2>&1 || build_rc=$?
  if [ "$build_rc" -ne 0 ]; then
    printf '%s\n' "header_guard is refused by the shipped compiler (rc=$build_rc): $(hosted_message "$WORK/cr_header_guard.log")" > "$WORK/why"
    return 1
  fi
  "$WORK/cr_header_guard$EXE" > "$WORK/out_cr_header_guard.txt" 2> /dev/null || rc=$?
  [ "$rc" -eq 0 ] && return 0
  printf '%s\n' "the shipped compiler's build of header_guard exited $rc" > "$WORK/why"
  return 1
}
header_guard_port() {
  local run_rc=0
  rm -f "$WORK/iyi_header_guard$EXE"
  (cd "$HEADER_FORMS_DIR/src/guard" && IYI_PATH="$REPO_NATIVE/src" "$COMPILE" main.iyi -o "$WORK_NATIVE/iyi_header_guard$EXE" --target "$PORT_TARGET" --prelude) > "$WORK/iyi_header_guard.log" 2>&1 || {
    printf '%s\n' "header_guard is refused: $(port_message "$WORK/iyi_header_guard.log")" > "$WORK/why"
    return 1
  }
  "$WORK/iyi_header_guard$EXE" > "$WORK/out_iyi_header_guard.txt" 2> /dev/null || run_rc=$?
  [ "$run_rc" -eq 0 ] && cmp -s "$WORK/out_iyi_header_guard.txt" "$WORK/out_cr_header_guard.txt" && return 0
  printf '%s\n' "header_guard printed $(cat "$WORK/out_iyi_header_guard.txt") (rc=$run_rc), the shipped build $(cat "$WORK/out_cr_header_guard.txt")" > "$WORK/why"
  return 1
}
check_init_rank_run() {
  init_rank_port init_rank "$INIT_RANK_DIR" main.iyi && init_rank_port init_rank_root "$REPO" "$INIT_RANK_ROOT_DIR/main.iyi" "$INIT_RANK_ROOT_PATH" \
    && init_rank_port init_require "$REPO" "$INIT_REQUIRE_DIR/main.iyi" \
    && init_rank_port init_spelling "$INIT_SPELLING_DIR" main.iyi "$INIT_SPELLING_PATH" " +1" \
    && init_rank_port init_seed_wrap "$INIT_SPELLING_DIR" main.iyi "$INIT_SPELLING_PATH" 18446744073709551617 \
    && init_rank_port path_abs "$INIT_ABS_DIR" main.iyi "$INIT_ABS_PATH" 1 \
    && init_rank_port path_abs_release "$INIT_ABS_DIR" main.iyi "$INIT_ABS_PATH" 1 --release \
    && init_rank_port dot_root "$DOT_ROOT_DIR" main.iyi "$DOT_ROOT_PATH" 1 \
    && init_rank_port header_cwd_up "$HEADER_CWD_DIR/src" app/main.iyi \
    && init_rank_port header_cwd_in "$HEADER_CWD_DIR/src/app" main.iyi \
    && init_rank_port header_cwd_dots "$HEADER_CWD_DIR/src/sub" ../app/main.iyi \
    && init_rank_port header_bom "$HEADER_FORMS_DIR/src/bom" main.iyi \
    && init_rank_port header_crlf "$HEADER_CRLF_DIR" main.iyi \
    && header_guard_port
}
# header_guard prints its lines with the host's line ends.
init_rank_guard_is() {
  local got
  got=$(tr -d '\r' < "$WORK/out_cr_header_guard.txt")
  [ "$got" = "$(printf 'U\nE3')" ] && return 0
  printf '%s\n' "header_guard printed $(printf '%s' "$got" | tr '\n' ' ') from the shipped compiler's build, expected U E3" > "$WORK/why"
  return 1
}
rm -f "$WORK/why"
if init_rank_shipped init_rank "$INIT_RANK_DIR" main.iyi \
   && init_rank_shipped init_rank_root "$REPO" "$INIT_RANK_ROOT_DIR/main.iyi" "$INIT_RANK_ROOT_PATH" \
   && init_rank_shipped init_require "$REPO" "$INIT_REQUIRE_DIR/main.iyi" \
   && init_rank_is init_rank eabcZ && init_rank_is init_rank_root cebaZ \
   && init_rank_shipped init_spelling "$INIT_SPELLING_DIR" main.iyi "$INIT_SPELLING_PATH" " +1" \
   && init_rank_shipped init_seed_wrap "$INIT_SPELLING_DIR" main.iyi "$INIT_SPELLING_PATH" 18446744073709551617 \
   && init_rank_is init_require eaZ \
   && init_rank_is init_spelling UZYVE && init_rank_is init_seed_wrap ZUYVE \
   && init_rank_shipped path_abs "$INIT_ABS_DIR" main.iyi "$INIT_ABS_PATH" 1 \
   && init_rank_shipped path_abs_release "$INIT_ABS_DIR" main.iyi "$INIT_ABS_PATH" 1 --release && init_rank_is path_abs_release ZYUE \
   && init_rank_shipped dot_root "$DOT_ROOT_DIR" main.iyi "$DOT_ROOT_PATH" 1 \
   && init_rank_is dot_root YZWE \
   && init_rank_shipped header_cwd_up "$HEADER_CWD_DIR/src" app/main.iyi \
   && init_rank_shipped header_cwd_in "$HEADER_CWD_DIR/src/app" main.iyi \
   && init_rank_shipped header_cwd_dots "$HEADER_CWD_DIR/src/sub" ../app/main.iyi \
   && init_rank_is path_abs ZUYE \
   && init_rank_shipped header_bom "$HEADER_FORMS_DIR/src/bom" main.iyi \
   && init_rank_shipped header_crlf "$HEADER_CRLF_DIR" main.iyi \
   && header_guard_shipped \
   && init_rank_is header_bom BE && init_rank_is header_crlf CE \
   && init_rank_guard_is \
   && init_rank_is header_cwd_up UQE && init_rank_is header_cwd_in UQE && init_rank_is header_cwd_dots UQE \
   && check_init_rank_run; then
  echo "  compile_init_rank, compile_init_rank_root, compile_init_require, compile_init_spelling, compile_path_abs, compile_init_dot_root, compile_header_cwd: identical stdout ($(cat "$WORK/out_cr_path_abs.txt"), $(cat "$WORK/out_cr_dot_root.txt"), $(cat "$WORK/out_cr_header_cwd_in.txt"), $(cat "$WORK/out_cr_init_rank.txt"), $(cat "$WORK/out_cr_init_rank_root.txt"), $(cat "$WORK/out_cr_init_require.txt"), $(cat "$WORK/out_cr_init_spelling.txt"), $(cat "$WORK/out_cr_init_seed_wrap.txt"))"
else
  echo "  FAIL: the initialiser order diverged: $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_init_rank.log" "$WORK/cr_init_rank_root.log" 2>/dev/null
  status=1
fi
rm -f "$WORK/why"

echo
echo "== 2g. A require of a name with a non-ASCII character, and one with a .// prefix"
# `./ü/ö` is the file ü/ö.iyi: hosted reads a path as bytes, and the loader cut its candidates by character count (the
# string's `[]` counts bytes), looking for `ü/ö.iy`. Built on a host whose file names are UTF-8 (not Windows, whose
# ANSI file calls are not asked here) from a directory of the gate's own, and compared with the shipped compiler's build.
# Built by its relative name `main.iyi`, `.//ñ` is `ñ.iyi` as hosted's File.expand_path reads it (the empty name between
# the separators is none), not the absolute `/ñ.iyi`: the separators after a leading `./` go with it.
UTF8_DIR="$WORK/utf8_name"
check_utf8_name_run() {
  local run_rc=0
  rm -f "$WORK/iyi_utf8$EXE"
  (cd "$UTF8_DIR" && port_compile "$WORK_NATIVE/iyi_utf8$EXE" main.iyi) > "$WORK/iyi_utf8.log" 2>&1 || {
    printf '%s\n' "the utf8 name fixture is refused: $(port_message "$WORK/iyi_utf8.log")" > "$WORK/why"
    return 1
  }
  "$WORK/iyi_utf8$EXE" > "$WORK/out_iyi_utf8.txt" 2> /dev/null || run_rc=$?
  [ "$run_rc" -eq 0 ] && cmp -s "$WORK/out_iyi_utf8.txt" "$WORK/out_cr_utf8.txt" && return 0
  printf '%s\n' "the utf8 name fixture printed $(cat "$WORK/out_iyi_utf8.txt") (rc=$run_rc), the shipped compiler's build $(cat "$WORK/out_cr_utf8.txt")" > "$WORK/why"
  return 1
}
if [ "$HOST_OS" = windows ]; then
  echo "  host-limited: not built on $HOST_ID"
else
  rm -rf "$UTF8_DIR"
  mkdir -p "$UTF8_DIR/ü"
  printf 'lib LibC\n  fun putchar(c : Int32) : Int32\nend\n\nrequire "./ü/ö"\nrequire "./é"\nrequire ".//ñ"\nrequire "./ü/*"\nLibC.putchar(90)\n' > "$UTF8_DIR/main.iyi"
  printf 'lib LibC\n  fun putchar(c : Int32) : Int32\nend\n\nLibC.putchar(111)\n' > "$UTF8_DIR/ü/ö.iyi"
  printf 'lib LibC\n  fun putchar(c : Int32) : Int32\nend\n\nLibC.putchar(101)\n' > "$UTF8_DIR/é.iyi"
  printf 'lib LibC\n  fun putchar(c : Int32) : Int32\nend\n\nLibC.putchar(110)\n' > "$UTF8_DIR/ñ.iyi"
  printf 'lib LibC\n  fun putchar(c : Int32) : Int32\nend\n\nLibC.putchar(97)\n' > "$UTF8_DIR/ü/ä.cr"
  set +e
  (cd "$UTF8_DIR" && "$IYI" build --prelude=empty -o "$WORK_NATIVE/cr_utf8$EXE" main.iyi) > "$WORK/cr_utf8.log" 2>&1
  shipped_utf8_build=$?
  "$WORK/cr_utf8$EXE" > "$WORK/out_cr_utf8.txt" 2> /dev/null
  shipped_utf8_rc=$?
  set -e
  if [ "$shipped_utf8_build" -eq 0 ] && [ "$shipped_utf8_rc" -eq 0 ] && check_utf8_name_run; then
    echo "  non-ASCII names: identical stdout ($(cat "$WORK/out_cr_utf8.txt")) from ./ü/ö, ./é, .//ñ and ./ü/*"
  else
    echo "  FAIL: the non-ASCII name fixture diverged: shipped build=$shipped_utf8_build rc=$shipped_utf8_rc; $(cat "$WORK/why" 2>/dev/null)"
    cat "$WORK/cr_utf8.log"
    status=1
  fi
  rm -f "$WORK/why"
fi

echo
echo "== 2h. A require found on IYI_PATH, the names of an import, a private name, an enum under an imported type, a hook's require"
# compile_require_path: a require of a name that does not start with a dot is read on each search root as written, in order
# (hosted IyiPath#find_in_iyi_path): the name with .iyi or .cr, a shard's <name>/src, name/<basename>.cr, a glob. The
# requiring file's directory is no root (q9.iyi beside the entry prints N and is never read), and a root written `.` is one (dot.iyi).
# compile_header_names: `import a/b::{x}` and `import a/b::*` name the module `A::B` the path spells (SPEC.md R-1); a file
# that declares another module, or none, is refused with the sentence that says which. compile_private_file: a private
# top-level name is its file's own. compile_enum_import: `enum Base::Missing::Extra` under an imported `Base`.
# compile_finished_require: a require a `macro finished` hook writes loads nothing for a file the program has loaded.
RP_DIR="$REPO/bench/fixtures/compile_require_path"
RP_PATH="$REPO_NATIVE/bench/fixtures/compile_require_path/lib${path_separator}$REPO_NATIVE/bench/fixtures/compile_require_path/lib2${path_separator}$REPO_NATIVE/src"
RP_DOT_PATH="lib${path_separator}.${path_separator}$REPO_NATIVE/src"
HN_DIR="$REPO/bench/fixtures/compile_header_names"
HN_PATH="$REPO_NATIVE/bench/fixtures/compile_header_names/lib${path_separator}$REPO_NATIVE/src"
PF_DIR="$REPO/bench/fixtures/compile_private_file"
EI_DIR="$REPO/bench/fixtures/compile_enum_import"
GP_DIR="$REPO/bench/fixtures/compile_global_path"
MN_DIR="$REPO/bench/fixtures/compile_module_names"
RN_DIR="$REPO/bench/fixtures/compile_root_names"
SO_DIR="$REPO/bench/fixtures/compile_scope_owned"
ON_DIR="$REPO/bench/fixtures/compile_outer_names"
TN_DIR="$REPO/bench/fixtures/compile_template_names"
FR_DIR="$REPO/bench/fixtures/compile_finished_require"
# prelude_shipped / prelude_port TAG CWD ENTRY: the shipped build with its default prelude and the pure compiler's with --prelude,
# as header_guard is built; 0 when both build and the programs print the same.
prelude_shipped() {
  local tag=$1 cwd=$2 entry=$3 rc=0
  rm -f "$WORK/cr_$tag$EXE"
  (cd "$cwd" && "$IYI" build -o "$WORK_NATIVE/cr_$tag$EXE" "$entry") > "$WORK/cr_$tag.log" 2>&1 || {
    printf '%s\n' "the shipped compiler does not build it: $(tail -n 5 "$WORK/cr_$tag.log")" > "$WORK/why"
    return 1
  }
  "$WORK/cr_$tag$EXE" > "$WORK/out_cr_$tag.txt" 2> /dev/null || rc=$?
  [ "$rc" -eq 0 ] || printf '%s\n' "the shipped build ends with $rc" > "$WORK/why"
  [ "$rc" -eq 0 ]
}
prelude_port() {
  local tag=$1 cwd=$2 entry=$3 tier=${4:-} run_rc=0
  rm -f "$WORK/iyi_$tag$EXE"
  (cd "$cwd" && "$COMPILE" "$entry" -o "$WORK_NATIVE/iyi_$tag$EXE" --target "$PORT_TARGET" --prelude $tier) > "$WORK/iyi_$tag.log" 2>&1 || {
    printf '%s\n' "$tag is refused: $(port_message "$WORK/iyi_$tag.log")" > "$WORK/why"
    return 1
  }
  "$WORK/iyi_$tag$EXE" > "$WORK/out_iyi_$tag.txt" 2> /dev/null || run_rc=$?
  [ "$run_rc" -eq 0 ] && cmp -s "$WORK/out_iyi_$tag.txt" "$WORK/out_cr_$tag.txt" && return 0
  printf '%s\n' "$tag printed $(cat "$WORK/out_iyi_$tag.txt") (rc=$run_rc), the shipped build $(cat "$WORK/out_cr_$tag.txt")" > "$WORK/why"
  return 1
}
# refusal_shipped / refusal_port TAG CWD ENTRY [prelude]: both compilers refuse the entry, built from CWD; the shipped one's
# first Error line is in $WORK/msg_cr_TAG. refusal_port is 0 when the pure compiler refuses it (exit 1, no executable) with
# the same message.
refusal_shipped() {
  local tag=$1 cwd=$2 entry=$3 rc=0
  rm -f "$WORK/cr_$tag$EXE"
  if [ "${4:-}" = prelude ]; then
    (cd "$cwd" && "$IYI" build -o "$WORK_NATIVE/cr_$tag$EXE" "$entry") > "$WORK/cr_$tag.log" 2>&1 || rc=$?
  else
    (cd "$cwd" && "$IYI" build --prelude=empty -o "$WORK_NATIVE/cr_$tag$EXE" "$entry") > "$WORK/cr_$tag.log" 2>&1 || rc=$?
  fi
  hosted_message "$WORK/cr_$tag.log" > "$WORK/msg_cr_$tag.txt"
  [ "$rc" -ne 0 ] && [ -s "$WORK/msg_cr_$tag.txt" ]
}
refusal_port() {
  local tag=$1 cwd=$2 entry=$3 rc=0
  rm -f "$WORK/iyi_$tag$EXE"
  if [ "${4:-}" = prelude ]; then
    (cd "$cwd" && "$COMPILE" "$entry" -o "$WORK_NATIVE/iyi_$tag$EXE" --target "$PORT_TARGET" --prelude) > "$WORK/iyi_$tag.log" 2>&1 || rc=$?
  else
    (cd "$cwd" && "$COMPILE" "$entry" -o "$WORK_NATIVE/iyi_$tag$EXE" --target "$PORT_TARGET") > "$WORK/iyi_$tag.log" 2>&1 || rc=$?
  fi
  if [ "$rc" -eq 1 ] && [ ! -e "$WORK/iyi_$tag$EXE" ] && [ "$(port_message "$WORK/iyi_$tag.log")" = "$(cat "$WORK/msg_cr_$tag.txt")" ]; then
    return 0
  fi
  if [ "$rc" -eq 0 ]; then
    printf '%s\n' "$tag is built, the shipped compiler refuses it: $(cat "$WORK/msg_cr_$tag.txt")" > "$WORK/why"
  else
    printf '%s\n' "$tag is refused with another message: $(port_message "$WORK/iyi_$tag.log") (the shipped compiler: $(cat "$WORK/msg_cr_$tag.txt"))" > "$WORK/why"
  fi
  return 1
}
req_path_port() {
  init_rank_port req_path "$RP_DIR" main.iyi "$RP_PATH" && init_rank_port req_dot "$RP_DIR" dot.iyi "$RP_DOT_PATH"
}
# refusal_both TAG CWD ENTRY: the pure compiler refuses what the shipped compiler refused (refusal_shipped), in words of its own.
refusal_both() {
  local tag=$1 cwd=$2 entry=$3 rc=0
  rm -f "$WORK/iyi_$tag$EXE"
  (cd "$cwd" && IYI_PATH="$HN_PATH" "$COMPILE" "$entry" -o "$WORK_NATIVE/iyi_$tag$EXE" --target "$PORT_TARGET") > "$WORK/iyi_$tag.log" 2>&1 || rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$WORK/iyi_$tag$EXE" ] && return 0
  printf '%s\n' "$tag is built (rc=$rc), the shipped compiler refuses it: $(cat "$WORK/msg_cr_$tag.txt")" > "$WORK/why"
  return 1
}
header_names_port() {
  init_rank_port names_ok "$HN_DIR" ok.iyi "$HN_PATH" && refusal_port names_wrong "$HN_DIR" wrong.iyi \
    && refusal_port names_wrong_glob "$HN_DIR" wrong_glob.iyi && refusal_port names_none "$HN_DIR" none.iyi \
    && refusal_both names_other "$HN_DIR" other.iyi
}
private_file_port() {
  prelude_port private_ok "$PF_DIR" ok.iyi && prelude_port private_under "$PF_DIR" under_ok.iyi && refusal_port private_class "$PF_DIR" class_refused.iyi prelude \
    && refusal_port private_const "$PF_DIR" const_refused.iyi prelude && refusal_port private_require "$PF_DIR" require_refused.iyi prelude \
    && prelude_port private_two "$PF_DIR" two_files.iyi && refusal_port private_two_error "$PF_DIR" two_refused.iyi prelude
}
enum_import_port() {
  prelude_port enum_import "$EI_DIR" main.iyi
}
# An alias written as a proc literal's parameter or return type is the type it stands for.
proc_alias_port() {
  prelude_port proc_alias "$REPO/bench/fixtures/compile_proc_alias" main.iyi
}
# A block's output binds a free variable written beside a nil (`R?`) from a union the block answers.
free_block_output_port() {
  prelude_port free_block_output "$REPO/bench/fixtures/compile_free_block_output" main.iyi
}
# An alias is read with the imports of the file that wrote it, and a block parameter written with one is the type it names.
alias_imports_port() {
  prelude_port alias_imports "$REPO/bench/fixtures/compile_alias_imports" main.iyi
}
# A receiverless call the receiver's own defs do not take (another count of arguments) asks the imports next.
scope_fallthrough_port() {
  prelude_port scope_fallthrough "$REPO/bench/fixtures/compile_scope_fallthrough" main.iyi
}
# A tuple assigned to a union that holds only a compatible tuple is converted to it first.
tuple_union_cast_port() {
  prelude_port tuple_union_cast "$REPO/bench/fixtures/compile_tuple_union_cast" main.iyi
}
# A macro another module exports is called by the file that imports it.
import_macro_port() {
  prelude_port import_macro "$REPO/bench/fixtures/compile_import_macro" main.iyi
}
# A struct assigned where the trait it implements is the union's member keeps its tag and payload.
struct_trait_union_port() {
  prelude_port struct_trait_union "$REPO/bench/fixtures/compile_struct_trait_union" main.iyi
}
# A lib argument converted by its type's `to_unsafe` is that call's value.
lib_to_unsafe_port() {
  prelude_port lib_to_unsafe "$REPO/bench/fixtures/compile_lib_to_unsafe" main.iyi
}
# A constant that is a path to a constant of another type than an integer or enum is initialised at run time.
const_path_value_port() {
  prelude_port const_path_value "$REPO/bench/fixtures/compile_const_path_value" main.iyi
}
# An instance typed with a call on a generic class that had no instance yet, taken by code the first typing refuses for it.
late_taken_port() {
  prelude_port late_taken "$REPO/bench/fixtures/compile_late_taken" main.iyi
}
# A call on a virtual receiver typed before its generic subclass had an instance: the defs that hold it are typed again.
late_branch_port() {
  prelude_port late_branch "$REPO/bench/fixtures/compile_late_branch" main.iyi && typed_once_port compile_late_branch
}
# The same with what such a def is typed with: blocks kept and given, procs, constants, a variable of the top level a proc assigns.
late_again_port() {
  prelude_port late_again "$REPO/bench/fixtures/compile_late_again" main.iyi && typed_once_port compile_late_again
}
# The value an instance variable has in its class's body reaches the late call: the program is typed from source again.
late_values_port() {
  prelude_port late_values "$REPO/bench/fixtures/compile_late_values" main.iyi
}
# So is one where a constant's value reaches it.
late_const_port() {
  prelude_port late_const "$REPO/bench/fixtures/compile_late_const" main.iyi
}
# A def that calls one still being typed, which meets the late call afterwards.
late_ring_port() {
  prelude_port late_ring "$REPO/bench/fixtures/compile_late_ring" main.iyi && typed_once_port compile_late_ring
}
# typed_once_port FIXTURE: the program is typed from source once, however often a def of it is.
typed_once_port() {
  local runs
  "$COMPILE" "$REPO_NATIVE/bench/fixtures/$1/main.iyi" -o "$WORK_NATIVE/typings$EXE" --target "$PORT_TARGET" --prelude --probe-phase > "$WORK/typings.log" 2>&1
  runs=$(grep -c '^\[phase\] bodies: start' "$WORK/typings.log" || true)
  [ "$runs" -eq 1 ] && return 0
  printf '%s\n' "$1 was typed $runs times, once is enough" > "$WORK/why"
  return 1
}
# An `if` with a leaf call in one branch has the type of the other.
leaf_branch_port() {
  prelude_port leaf_branch "$REPO/bench/fixtures/compile_leaf_branch" main.iyi
}
# A macro one file imported is found by a call a macro's expansion wrote in another file.
macro_program_wide_port() {
  prelude_port macro_program_wide "$REPO/bench/fixtures/compile_macro_program_wide" main.iyi
}
# pointerof of a local of a SharedProc.of block.
share_pointerof_port() {
  prelude_port share_pointerof "$REPO/bench/fixtures/compile_share_pointerof" main.iyi
}
# A proc literal passed to a C function is its function pointer.
proc_to_c_port() {
  prelude_port proc_to_c "$REPO/bench/fixtures/compile_proc_to_c" main.iyi
}
# A value above 128 bytes through a proc literal and a proc call travels through memory, as a def's does.
proc_indirect_port() {
  prelude_port proc_indirect "$REPO/bench/fixtures/compile_proc_indirect" main.iyi
}
# The variables of a file's own code are that file's, whatever another file calls its own and whatever closes over them.
file_variables_port() {
  prelude_port file_variables "$REPO/bench/fixtures/compile_file_variables" main.iyi \
    && prelude_port file_variables "$REPO/bench/fixtures/compile_file_variables" main.iyi --release
}
# What reads a parenthesised expression that ends in a leaf call is untyped, not refused.
leaf_paren_port() {
  prelude_port leaf_paren "$REPO/bench/fixtures/compile_leaf_paren" main.iyi
}
# So does a yield whose block ends in a leaf call.
leaf_yield_port() {
  prelude_port leaf_yield "$REPO/bench/fixtures/compile_leaf_yield" main.iyi
}
# A variable an `&&` assigns such a call to has no type where the condition holds: the branch that reads it is no refusal.
leaf_assign_port() {
  prelude_port leaf_assign "$REPO/bench/fixtures/compile_leaf_assign" main.iyi
}
# A field of a C struct held by another C struct is set where the outer one lives.
c_struct_nested_port() {
  prelude_port c_struct_nested "$REPO/bench/fixtures/compile_c_struct_nested" main.iyi
}
# `offsetof(T, @x)` and `typeof(@x)` in a proc literal read no self.
proc_offsetof_port() {
  prelude_port proc_offsetof "$REPO/bench/fixtures/compile_proc_offsetof" main.iyi
}
# An instance variable written with its own generic class, which has subclasses, is typed for each instance.
generic_self_ref_port() {
  prelude_port generic_self_ref "$REPO/bench/fixtures/compile_generic_self_ref" main.iyi
}
# A block that ends in nil and is left by a `next` with an object yields the null reference.
block_nil_value_port() {
  prelude_port block_nil_value "$REPO/bench/fixtures/compile_block_nil_value" main.iyi
}
# A class variable written with a class that has subclasses holds any of them.
class_var_base_port() {
  prelude_port class_var_base "$REPO/bench/fixtures/compile_class_var_base" main.iyi
}
# A def of a base class run on any of its subclasses reads the class variable copy of the class it runs on.
class_var_virtual_port() {
  prelude_port class_var_virtual "$REPO/bench/fixtures/compile_class_var_virtual" main.iyi
}
# A struct in a tuple that is an instance variable or a getter's answer is changed inside the tuple.
tuple_element_receiver_port() {
  prelude_port tuple_element_receiver "$REPO/bench/fixtures/compile_tuple_element_receiver" main.iyi
}
# A cast that is truthy does not narrow the variable it casts.
cast_no_narrow_port() {
  prelude_port cast_no_narrow "$REPO/bench/fixtures/compile_cast_no_narrow" main.iyi
}
# A loop in a branch that narrowed a variable out leaves the variable the type it assigns.
loop_narrowed_out_port() {
  prelude_port loop_narrowed_out "$REPO/bench/fixtures/compile_loop_narrowed_out" main.iyi
}
# A block in a branch that narrowed a variable out gives the variable the type it assigns.
block_narrowed_out_port() {
  prelude_port block_narrowed_out "$REPO/bench/fixtures/compile_block_narrowed_out" main.iyi
}
# A pointer to a local that holds another type at another time is typed over both.
pointer_of_union_port() {
  prelude_port pointer_of_union "$REPO/bench/fixtures/compile_pointer_of_union" main.iyi
}
# A body that closes over a variable it assigns again is typed again by itself, and the program is typed from source once.
# What a thrown-away pass gave the classes the next one does not find.
DISCARDED_DIR="$REPO/bench/fixtures/compile_discarded_pass"
# chain.iyi without MainVisitor::STRAY_BUDGET types its last def 2^17 times, for minutes and gigabytes. A machine fast
# enough to end that within the time limit is told by the memory: 0.3 GB with the budget and 6 GB without. Windows
# Python reports none, and there the time has been enough.
discarded_chain_port() {
  rm -f "$WORK/iyi_discarded_chain$EXE"
  (cd "$DISCARDED_DIR" && "$PY" -c 'import subprocess, sys
code = subprocess.run(sys.argv[1:], stdin=subprocess.DEVNULL, timeout=60).returncode
if sys.platform != "win32":
    import resource
    peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss // (1024 if sys.platform == "darwin" else 1)
    if peak > 2 << 20:
        sys.exit("the compiler took %d MB" % (peak >> 10))
sys.exit(code)' \
    "$COMPILE" chain.iyi -o "$WORK_NATIVE/iyi_discarded_chain$EXE" --target "$PORT_TARGET" --prelude) > "$WORK/iyi_discarded_chain.log" 2>&1 \
    || { set_why "chain.iyi is not compiled within 60 s and 2 GB: $(tail -n 2 "$WORK/iyi_discarded_chain.log")"; return 1; }
  "$WORK/iyi_discarded_chain$EXE" > "$WORK/out_iyi_discarded_chain.txt" 2> /dev/null \
    && cmp -s "$WORK/out_iyi_discarded_chain.txt" "$WORK/out_cr_discarded_chain.txt" && return 0
  set_why "chain.iyi printed $(cat "$WORK/out_iyi_discarded_chain.txt")"
  return 1
}
discarded_pass_port() {
  prelude_port discarded_main "$DISCARDED_DIR" main.iyi && prelude_port discarded_closed "$DISCARDED_DIR" closed.iyi \
    && prelude_port discarded_twice "$DISCARDED_DIR" twice.iyi && prelude_port discarded_retyped "$DISCARDED_DIR" retyped.iyi \
    && prelude_port discarded_constant "$DISCARDED_DIR" constant.iyi
}
closed_over_port() {
  prelude_port closed_over "$REPO/bench/fixtures/compile_closed_over" main.iyi && typed_once_port compile_closed_over
}
# typed_again FIXTURE OUTPUT REASON..: the program prints OUTPUT, with `|` for each line's end, and is typed from source once and once more for each REASON,
# in this order. The shipped compiler ends with "you've found a bug" on twice.iyi.
typed_again() {
  local runs why times=$(($# - 1)) reasons
  reasons=$(printf '%s\n' "${@:3}")
  printf '%s' "$2" | tr '|' '\n' > "$WORK/out_cr_typed_$1.txt"
  prelude_port "typed_$1" "$REPO/bench/fixtures/compile_typed_again" "$1.iyi" || return 1
  "$COMPILE" "$REPO_NATIVE/bench/fixtures/compile_typed_again/$1.iyi" -o "$WORK_NATIVE/typings$EXE" --target "$PORT_TARGET" --prelude --probe-phase > "$WORK/typings.log" 2>&1
  runs=$(grep -c '^\[phase\] bodies: start' "$WORK/typings.log" || true)
  why=$(tr -d '\r' < "$WORK/typings.log" | sed -n 's/^typed again: //p')
  [ "$runs" -eq "$times" ] && [ "$why" = "$reasons" ] && return 0
  printf '%s\n' "$1.iyi was typed $runs times, $times expected; typed again for: ${why:-nothing}" > "$WORK/why"
  return 1
}
# A channel of a class with a class below it takes the address of a local that is of the hierarchy already; a local read as its
# one class before its address is taken has the program typed again. A refused write through a pointer has it typed twice more: for the pointer
# to both classes, then for the local. A variable of a closure's own that a closure in it writes has it typed again too, and not
# the body in passes, which would leave the copies of its first pass on a class.
typed_again_port() {
  typed_again once "4|3|Square|4|" &&
    typed_again nested_copies "aA|aA|bs|SSaC|aA|aA|bs|SSaC|" "a variable a closure reads" &&
    typed_again twice "34|Shape 3|Square 4|" "\`local\`, a local whose address is taken" &&
    typed_again refused "3|" "\`shape\`, a local whose address is taken" "\`shape\`, a local whose address is taken"
}
# A def that calls the copies of a def that asks for its class is not typed again by itself, and neither is one that makes them
# then, or whose macro lists them.
late_copies_port() {
  local why="a refusal that another typing may take back"
  typed_again copied "AD+N|false|" "$why" && typed_again copies "none|C|B|C|" "$why" && typed_again listed '["names"]|nil|C1|["names"]|4|' "$why"
}
# A program whose reads were typed again on the spot, and whose library the linker does not find, is refused after one typing.
unlinked_port() {
  local runs
  "$COMPILE" "$REPO_NATIVE/bench/fixtures/compile_typed_again/unlinked.iyi" -o "$WORK_NATIVE/unlinked$EXE" --target "$PORT_TARGET" --prelude --probe-phase > "$WORK/unlinked.log" 2>&1
  runs=$(grep -c '^\[phase\] bodies: start' "$WORK/unlinked.log" || true)
  [ "$runs" -eq 1 ] && grep -q 'no_such_library_of_iyi' "$WORK/unlinked.log" && return 0
  printf '%s\n' "unlinked.iyi was typed $runs times, 1 expected: $(tail -1 "$WORK/unlinked.log")" > "$WORK/why"
  return 1
}
# A test for one of two classes is not a test for the class both come from.
is_a_union_port() {
  prelude_port is_a_union "$REPO/bench/fixtures/compile_is_a_union" main.iyi
}
# A trait asked of a value whose class does not implement it: the classes below that do answer it.
trait_below_port() {
  prelude_port trait_below "$REPO/bench/fixtures/compile_trait_below" main.iyi
}
# A trait nothing implements: the code that would call a value of it is built, and never runs.
trait_nobody_port() {
  prelude_port trait_nobody "$REPO/bench/fixtures/compile_trait_nobody" main.iyi
}
# A class method called through a value's class, a class value, by name and with super is one function.
class_methods_port() {
  prelude_port class_methods "$REPO/bench/fixtures/compile_class_methods" main.iyi
}
# What a generic class writes about its parameter in its variables' types; a getter wider than its variable.
generic_holds_port() {
  prelude_port generic_holds "$REPO/bench/fixtures/compile_generic_holds" main.iyi
}
# A `defer` in a spawned block runs at its end.
defer_in_spawn_port() {
  prelude_port defer_in_spawn "$REPO/bench/fixtures/compile_defer_in_spawn" main.iyi
}
# A def that reaches itself through a call one of several classes answers has the types the others give.
recursive_dispatch_port() {
  prelude_port recursive_dispatch "$REPO/bench/fixtures/compile_recursive_dispatch" main.iyi
}
# What an enum's method, a constant of a class body and an `initialize` over a trait's variable write bare.
class_bodies_port() {
  prelude_port class_bodies "$REPO/bench/fixtures/compile_class_bodies" main.iyi
}
# An argument of a recursive alias's type is, in the def, what the alias stands for.
recursive_alias_port() {
  prelude_port recursive_alias "$REPO/bench/fixtures/compile_recursive_alias" main.iyi
}
# A recursive alias named in a union inside its own value (`A?`), and the same alias named bare, which is refused.
recursive_alias_union_port() {
  local file
  prelude_port recursive_alias_union "$REPO/bench/fixtures/compile_recursive_alias_union" main.iyi || return 1
  for file in nilable through order; do
    refusal_port "recursive_alias_endless_$file" "$REPO/bench/fixtures/compile_recursive_alias_endless" "$file.iyi" prelude || return 1
  done
}
# A value typed as a recursive alias (`a[0]` of an Array(Nest)): its methods, members, size and restrictions.
recursive_alias_value_port() {
  prelude_port recursive_alias_value "$REPO/bench/fixtures/compile_recursive_alias_value" main.iyi \
    && refusal_port recursive_alias_value_refused "$REPO/bench/fixtures/compile_recursive_alias_value_refused" main.iyi prelude
}
# A value of a recursive alias against a written type: what names the alias takes it, what writes out what it stands for
# refuses it.
AD_DIR="$REPO/bench/fixtures/compile_alias_declared"
AD_REFUSED="local later ivar cvar const return return_first proc_return proc_call block yield"
alias_declared_port() {
  local file
  prelude_port alias_declared "$AD_DIR" main.iyi || return 1
  for file in $AD_REFUSED; do
    refusal_port "alias_declared_$file" "$AD_DIR" "$file.iyi" prelude || return 1
  done
}
# An alias that names itself through pointers alone is one word. The hosted compiler overflows its stack on it, so the
# output is written here.
alias_self_pointer_port() {
  printf '0\n2\ntrue\n8\n8\n8\n8\n8\n0\n0\n' > "$WORK/out_cr_alias_self_pointer.txt"
  prelude_port alias_self_pointer "$REPO/bench/fixtures/compile_alias_self_pointer" main.iyi
}
# A struct that holds itself through a trait, an abstract struct, a tuple or an alias has no size; through an array it has.
RS_DIR="$REPO/bench/fixtures/compile_recursive_struct"
recursive_struct_port() {
  prelude_port recursive_struct_ok "$RS_DIR" ok.iyi && refusal_port recursive_struct_trait "$RS_DIR" trait.iyi prelude \
    && refusal_port recursive_struct_base "$RS_DIR" base.iyi prelude && refusal_port recursive_struct_tuple "$RS_DIR" tuple.iyi prelude \
    && refusal_port recursive_struct_alias "$RS_DIR" alias.iyi prelude
}
# A def that calls itself in a block another def captures types the block with its own type.
recursive_block_port() {
  prelude_port recursive_block "$REPO/bench/fixtures/compile_recursive_block" main.iyi
}
# An abstract def of a generic, answered where the parameter is a class with subclasses, a tuple, a proc or a type of the class's own parameters.
abstract_generic_port() {
  prelude_port abstract_generic "$REPO/bench/fixtures/compile_abstract_generic" main.iyi
}
# The names a block's parameters take a tuple apart into are the block's own.
unpacked_scope_port() {
  prelude_port unpacked_scope "$REPO/bench/fixtures/compile_unpacked_scope" main.iyi
}
# A kept block's parameters are its own, one by one, unpacked or as a splat, and a class variable read in a proc is the copy of
# the class self is. The shipped compiler writes the variables around the block and builds neither of the others.
kept_block_parameters_port() {
  cp "$REPO/bench/fixtures/compile_kept_block_parameters/main.expected" "$WORK/out_cr_kept_block_parameters.txt"
  prelude_port kept_block_parameters "$REPO/bench/fixtures/compile_kept_block_parameters" main.iyi
}
# A block kept as a proc takes a tuple apart for its parameters, and packs what a splat parameter takes.
captured_unpack_port() {
  prelude_port captured_unpack "$REPO/bench/fixtures/compile_captured_unpack" main.iyi
}
# typeof of a call that never returns is a class value.
typeof_noreturn_port() {
  prelude_port typeof_noreturn "$REPO/bench/fixtures/compile_typeof_noreturn" main.iyi
}
# The arguments a captured block names no parameter for have names no `&.` parameter has.
block_missing_params_port() {
  prelude_port block_missing_params "$REPO/bench/fixtures/compile_block_missing_params" main.iyi
}
# A variable a closure assigns another type to holds the parameter it is, too.
closured_param_port() {
  prelude_port closured_param "$REPO/bench/fixtures/compile_closured_param" main.iyi
}
# `next` in a block typed ahead of its def's body is that block's own.
block_next_scope_port() {
  prelude_port block_next_scope "$REPO/bench/fixtures/compile_block_next_scope" main.iyi
}
# A def added to a primitive type is typed by its calls only.
primitive_def_port() {
  prelude_port primitive_def "$REPO/bench/fixtures/compile_primitive_def" main.iyi
}
# A proc literal given with `&` to a method that yields captures what it reads.
yielded_proc_port() {
  prelude_port yielded_proc "$REPO/bench/fixtures/compile_yielded_proc" main.iyi
}
# A primitive called with its argument's name.
named_primitive_port() {
  prelude_port named_primitive "$REPO/bench/fixtures/compile_named_primitive" main.iyi
}
# A tuple's member read where another arm of the union is indexed by a method.
mixed_index_port() {
  prelude_port mixed_index "$REPO/bench/fixtures/compile_mixed_index" main.iyi
}
# A block with several parameters takes a tuple apart, also where the def's free variable is what the block answers.
block_tuple_port() {
  prelude_port block_tuple "$REPO/bench/fixtures/compile_block_tuple" main.iyi
}
# A def that keeps its block and calls itself with another one is one typed def.
block_recursion_port() {
  prelude_port block_recursion "$REPO/bench/fixtures/compile_block_recursion" main.iyi
}
# `Proc(Int32, Nil)` takes a proc of any result, `Int32 -> Nil` only its own.
proc_result_port() {
  prelude_port proc_result "$REPO/bench/fixtures/compile_proc_result" main.iyi
}
# A type written beside a free variable is the one its def's file names.
union_free_port() {
  prelude_port union_free "$REPO/bench/fixtures/compile_union_free" main.iyi
}
# A module's includers, generic ones with subclasses included, and classes as a generic's argument.
module_generic_port() {
  prelude_port module_generic "$REPO/bench/fixtures/compile_module_generic" main.iyi
}
# A macro reads the type of an instance variable as any type: its members, arguments, methods and variables.
field_unions_port() {
  prelude_port field_unions "$REPO/bench/fixtures/compile_field_unions" main.iyi
}
# A splat in a yield gives the tuple's members, and a block's splat parameter takes what the others leave.
block_splat_port() {
  prelude_port block_splat "$REPO/bench/fixtures/compile_block_splat" main.iyi
}
# A block inside a proc literal that a constant or a class variable is first given.
initializer_blocks_port() {
  prelude_port initializer_blocks "$REPO/bench/fixtures/compile_initializer_blocks" main.iyi
}
# A parallel unit reaches module state that is Share, or that a claim covers.
unit_reach_port() {
  prelude_port unit_reach "$REPO/bench/fixtures/compile_unit_reach" main.iyi
}
# A parameter may be written with a type no value is stored as, inside a union, a tuple, a splat or a proc.
abstract_arguments_port() {
  prelude_port abstract_arguments "$REPO/bench/fixtures/compile_abstract_arguments" main.iyi
}
# An instance variable first given `Bytes.new(16)`, and an array of a recursive alias as a default.
alias_uses_port() {
  prelude_port alias_uses "$REPO/bench/fixtures/compile_alias_uses" main.iyi
}
# An `initialize` calls a def whose default reads self before every variable is set.
initialize_default_port() {
  prelude_port initialize_default "$REPO/bench/fixtures/compile_initialize_default" main.iyi
}
# LLVM's bit intrinsics bound by a lib, at each width.
bit_intrinsics_port() {
  prelude_port bit_intrinsics "$REPO/bench/fixtures/compile_bit_intrinsics" main.iyi
}
# A block leaves its writer's variable an object of a subclass, which its next turn reads.
block_leaves_subclass_port() {
  prelude_port block_leaves_subclass "$REPO/bench/fixtures/compile_block_leaves_subclass" main.iyi
}
# Overloads for static arrays of two sizes, named by an alias.
alias_array_size_port() {
  prelude_port alias_array_size "$REPO/bench/fixtures/compile_alias_array_size" main.iyi \
    && refusal_port alias_array_size_refused "$REPO/bench/fixtures/compile_alias_array_size_refused" main.iyi prelude
}
# What an alias names that cannot be stored is refused where two overloads are compared.
alias_unstored_port() {
  refusal_port alias_union_refused "$REPO/bench/fixtures/compile_alias_union_refused" main.iyi prelude \
    && refusal_port alias_argument_refused "$REPO/bench/fixtures/compile_alias_argument_refused" main.iyi prelude
}
# A tuple of a class and one of its hierarchy print alike and are two types.
tuple_hierarchy_port() {
  prelude_port tuple_hierarchy "$REPO/bench/fixtures/compile_tuple_hierarchy" main.iyi
}
# A union's class object is met by no class of its members, and a class below a generic instance is no restriction of
# the generic class above that instance's own.
union_class_and_chain_order_port() {
  prelude_port union_class_and_chain_order "$REPO/bench/fixtures/compile_union_class_and_chain_order" main.iyi
}
# What `typeof` names of a proc around a loop, of a narrowed value beside an instance only named, and of a cast with no type.
typeof_rows_port() {
  prelude_port typeof_rows "$REPO/bench/fixtures/compile_typeof_rows" main.iyi
}
# The class variables of a file another one imports, declared with a class and with an alias.
imported_class_var_port() {
  prelude_port imported_class_var "$REPO/bench/fixtures/compile_imported_class_var" main.iyi
}
# LLVM's intrinsics a lib binds that the IR has no instruction for.
lib_intrinsics_port() {
  prelude_port lib_intrinsics "$REPO/bench/fixtures/compile_lib_intrinsics" main.iyi
}
# The intrinsics that are instructions of the processor, and the ones of the stack pointer.
processor_intrinsics_port() {
  prelude_port processor_intrinsics "$REPO/bench/fixtures/compile_processor_intrinsics" main.iyi
}
# `llvm.debugtrap` ends the program as the shipped build of it does, behind the same output.
debugtrap_port() {
  local cwd="$REPO/bench/fixtures/compile_debugtrap" shipped=0 port=0
  rm -f "$WORK/cr_debugtrap$EXE" "$WORK/iyi_debugtrap$EXE"
  (cd "$cwd" && "$IYI" build -o "$WORK_NATIVE/cr_debugtrap$EXE" main.iyi) > "$WORK/cr_debugtrap.log" 2>&1 || {
    set_why "the shipped compiler does not build debugtrap: $(tail -n 5 "$WORK/cr_debugtrap.log")"
    return 1
  }
  (cd "$cwd" && "$COMPILE" main.iyi -o "$WORK_NATIVE/iyi_debugtrap$EXE" --target "$PORT_TARGET" --prelude) > "$WORK/iyi_debugtrap.log" 2>&1 || {
    set_why "debugtrap is refused: $(port_message "$WORK/iyi_debugtrap.log")"
    return 1
  }
  { "$WORK/cr_debugtrap$EXE" > "$WORK/out_cr_debugtrap.txt"; } 2> /dev/null || shipped=$?
  { "$WORK/iyi_debugtrap$EXE" > "$WORK/out_iyi_debugtrap.txt"; } 2> /dev/null || port=$?
  [ "$shipped" -ne 0 ] && [ "$port" -eq "$shipped" ] && cmp -s "$WORK/out_iyi_debugtrap.txt" "$WORK/out_cr_debugtrap.txt" && return 0
  set_why "debugtrap ends with $port, the shipped build of it with $shipped"
  return 1
}
# A name that is not lowered, written only where it is never called.
intrinsic_dead_port() {
  prelude_port intrinsic_dead "$REPO/bench/fixtures/compile_intrinsic_dead" main.iyi
}
# intrinsic_refused TAG DIR TARGET TEXT: the port refuses DIR's program for TARGET, in the analysis, which `iyi check`
# runs, with TEXT in the message.
intrinsic_refused() {
  local tag=$1 cwd=$2 target=$3 text=$4 rc=0
  rm -f "$WORK/iyi_$tag$EXE"
  (cd "$cwd" && "$COMPILE" main.iyi -o "$WORK_NATIVE/iyi_$tag$EXE" --target "$target" --prelude) > "$WORK/iyi_$tag.log" 2>&1 || rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$WORK/iyi_$tag$EXE" ] && grep -Fq -- "$text" "$WORK/iyi_$tag.log" && ! grep -Fq -- "lower: the lib fun" "$WORK/iyi_$tag.log" && return 0
  set_why "$tag for $target ends with $rc: $(port_message "$WORK/iyi_$tag.log")"
  return 1
}
intrinsic_refused_port() {
  intrinsic_refused intrinsic_unlowered "$REPO/bench/fixtures/compile_intrinsic_unlowered_refused" "$PORT_TARGET" \
      'the lib fun crc binds the LLVM intrinsic llvm.x86.sse42.crc32.32.8, which this compiler does not lower: write the instructions with `asm`' \
    && intrinsic_refused intrinsic_processor "$REPO/bench/fixtures/compile_intrinsic_processor_refused" wasm32-wasi \
      'the lib fun pause binds the LLVM intrinsic llvm.x86.sse2.pause, which is an instruction of x86_64, and this program is built for wasm32'
}
# An object given to C, as an argument or as a struct's field, is what its `to_unsafe` returns.
c_conversion_port() {
  prelude_port c_conversion "$REPO/bench/fixtures/compile_c_conversion" main.iyi
}
# A type argument that is the size of a type.
measured_arguments_port() {
  prelude_port measured_arguments "$REPO/bench/fixtures/compile_measured_arguments" main.iyi \
    && refusal_port measured_grown "$REPO/bench/fixtures/compile_measured_grown_refused" main.iyi prelude \
    && refusal_port measured_declared "$REPO/bench/fixtures/compile_measured_declared_refused" main.iyi prelude
}
# A type names its parents by aliases of generic instances, and overloads are compared through them.
alias_parents_port() {
  prelude_port alias_parents "$REPO/bench/fixtures/compile_alias_parents" main.iyi
}
# `macro finished` in an enum and in a trait.
nested_finished_port() {
  prelude_port nested_finished "$REPO/bench/fixtures/compile_nested_finished" main.iyi
}
# A C struct takes the fields of another lib's struct.
c_struct_other_lib_port() {
  prelude_port c_struct_other_lib "$REPO/bench/fixtures/compile_c_struct_other_lib" main.iyi
}
# Yields that lend one block scopes of different types, where no call of the block is the scope's.
yield_scope_unread_port() {
  prelude_port yield_scope_unread "$REPO/bench/fixtures/compile_yield_scope_unread" main.iyi
}
# What a macro asks of a type's relations: a superclass that is an instance, a module's variables, an instance's includers.
macro_type_links_port() {
  prelude_port macro_type_links "$REPO/bench/fixtures/compile_macro_type_links" main.iyi
}
# What the code behind a `defer` reads is what its cleanup left. Hosted reads the slot as another type, so the port is held to
# what the program says.
defer_left_port() {
  prelude_port defer_left "$REPO/bench/fixtures/compile_defer_left" main.iyi
}
# What a name first set on the right of an `&&` holds. Hosted reads nil there as another type, so the port is held to what the
# program says.
and_names_port() {
  prelude_port and_names "$REPO/bench/fixtures/compile_and_names" main.iyi
}
# A pointer to a local of a class is to its hierarchy. The hosted compiler has two such types, and does not build a program that
# writes an object of a class below through one: the output here is what the program says.
pointer_hierarchy_port() {
  prelude_port pointer_hierarchy "$REPO/bench/fixtures/compile_pointer_hierarchy" main.iyi
}
# A tuple made with an object of a class takes none of a class below it, and the refusal says what to write.
tuple_class_refused_port() {
  refusal_port tuple_class_refused "$REPO/bench/fixtures/compile_tuple_class_refused" main.iyi prelude
}
# A task's loop whose condition no value of the instance meets.
spawn_folded_loop_port() {
  prelude_port spawn_folded_loop "$REPO/bench/fixtures/compile_spawn_folded_loop" main.iyi
}
# A task that calls a def of `Proc` which calls the proc itself.
spawn_proc_call_port() {
  prelude_port spawn_proc_call "$REPO/bench/fixtures/compile_spawn_proc_call" main.iyi
}
# A proc literal written to answer a module or an alias of a union with itself in it.
proc_literal_module_port() {
  prelude_port proc_literal_module "$REPO/bench/fixtures/compile_proc_literal_module" main.iyi
}
# `initialize(*b)` beside `initialize(a, **o)`: a named argument stays named on its way through `new`.
new_double_splat_port() {
  prelude_port new_double_splat "$REPO/bench/fixtures/compile_new_double_splat" main.iyi
}
# A name a module defines and imports: the import's def takes what the own one does not.
import_beside_own_port() {
  prelude_port import_beside_own "$REPO/bench/fixtures/compile_import_beside_own" main.iyi
}
# The variable of a closure is Nil too where a path left it unassigned.
closure_unassigned_port() {
  prelude_port closure_unassigned "$REPO/bench/fixtures/compile_closure_unassigned" main.iyi
}
# What a kept block of a generic class answers, with a class as a generic's argument.
bound_arguments_port() {
  prelude_port bound_arguments "$REPO/bench/fixtures/compile_bound_arguments" main.iyi
}
# A kept block whose answer is written as an alias of a class.
block_alias_output_port() {
  prelude_port block_alias_output "$REPO/bench/fixtures/compile_block_alias_output" main.iyi
}
# What a local that holds one of several class objects answers, makes and may be given to.
class_objects_port() {
  prelude_port class_objects "$REPO/bench/fixtures/compile_class_objects" main.iyi
}
# A number for a parameter whose union does not write the def's free name.
free_beside_number_port() {
  prelude_port free_beside_number "$REPO/bench/fixtures/compile_free_beside_number" main.iyi
}
# Bodies of the library over a pointer the caller's module says it handles.
unsafe_tuples_port() {
  prelude_port unsafe_tuples "$REPO/bench/fixtures/compile_unsafe_tuples" main.iyi
}
# The right operand of an integer operator fits the left's type, or it is refused; the shipped compiler refuses both.
integer_operands_port() {
  prelude_port integer_operands "$REPO/bench/fixtures/compile_integer_operands" main.iyi
}
# Every pair of two types over the edges of both, and the sums that end in a panic.
integer_pairs_port() {
  prelude_port integer_pairs "$REPO/bench/fixtures/compile_integer_pairs" main.iyi "$@"
}
integer_overflow_port() {
  local asked rc
  (cd "$REPO/bench/fixtures/compile_integer_pairs" && "$COMPILE" overflow.iyi -o "$WORK_NATIVE/iyi_integer_overflow$EXE" --target "$PORT_TARGET" --prelude) > "$WORK/iyi_integer_overflow.log" 2>&1 || {
    echo "integer_overflow is refused: $(port_message "$WORK/iyi_integer_overflow.log")" > "$WORK/why"
    return 1
  }
  for asked in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24; do
    rc=0
    "$WORK/iyi_integer_overflow$EXE" "$asked" > "$WORK/out_iyi_integer_overflow.txt" 2>&1 || rc=$?
    if [ "$rc" -ne 1 ] || ! grep -q 'arithmetic overflow' "$WORK/out_iyi_integer_overflow.txt"; then
      echo "integer_overflow $asked ends with $rc: $(cat "$WORK/out_iyi_integer_overflow.txt")" > "$WORK/why"
      return 1
    fi
  done
}
INTEGER_REFUSED=(wider wider_bits signed unsigned narrow_signed union)
integer_refused_port() {
  local one
  for one in "${INTEGER_REFUSED[@]}"; do
    refusal_port "integer_$one" "$REPO/bench/fixtures/compile_integer_operands_refused" "$one.iyi" prelude || return 1
  done
}
# A table inside the text of an asm, on a boundary.
asm_align_port() {
  prelude_port asm_align "$REPO/bench/fixtures/compile_asm_align" main.iyi
}
# A constant whose value reaches a body that reads it.
constant_in_its_value_port() {
  prelude_port constant_in_its_value "$REPO/bench/fixtures/compile_constant_in_its_value" main.iyi
}
constant_through_a_def_port() {
  prelude_port constant_through_a_def "$REPO/bench/fixtures/compile_constant_in_its_value" through.iyi
}
# What `super` is given in a branch no value enters.
dead_super_port() {
  prelude_port dead_super "$REPO/bench/fixtures/compile_dead_super" main.iyi
}
# What is captured in another file or in a constant's value, beside a captured local of the program.
other_body_captured_port() {
  prelude_port other_body_captured "$REPO/bench/fixtures/compile_other_body_captured" main.iyi
}
first_value_captured_port() {
  prelude_port first_value_captured "$REPO/bench/fixtures/compile_other_body_captured" values.iyi
}
# One name in the bodies of two types, captured there.
body_locals_port() {
  prelude_port body_locals "$REPO/bench/fixtures/compile_body_locals" main.iyi
}
# A local a macro's text sets on one path, captured there.
macro_unset_locals_port() {
  prelude_port macro_unset_locals "$REPO/bench/fixtures/compile_macro_unset_locals" main.iyi
}
# What a function of a module's file calls bare, and what `self` is there.
class_functions_port() {
  prelude_port class_functions "$REPO/bench/fixtures/compile_class_functions" main.iyi
}
# Statements in the body of a type: whose class method a bare call is, and the order they run in.
body_statements_port() {
  prelude_port body_statements "$REPO/bench/fixtures/compile_body_statements" main.iyi
}
# A local no path has set, in the bodies of types and in a module's file; and what a trait's class variable begins with.
unset_locals_port() {
  prelude_port unset_locals "$REPO/bench/fixtures/compile_unset_locals" main.iyi
}
trait_class_variables_port() {
  prelude_port trait_class_variables "$REPO/bench/fixtures/compile_trait_class_variables" main.iyi
}
# A cast in a closure, of a variable a later assignment gives another type.
cast_in_closure_port() {
  prelude_port cast_in_closure "$REPO/bench/fixtures/compile_cast_in_closure" main.iyi
}
# A def of a generic class with a generic subclass, called where `is_a?` names the class without its arguments.
generic_superclass_port() {
  prelude_port generic_superclass "$REPO/bench/fixtures/compile_generic_superclass" main.iyi
}
# Code that never runs, whose variables a test left no value.
untyped_code_port() {
  prelude_port untyped_code "$REPO/bench/fixtures/compile_untyped_code" main.iyi &&
    prelude_port untyped_asked "$REPO/bench/fixtures/compile_untyped_code" asked.iyi
}
body_order_port() {
  prelude_port body_order "$REPO/bench/fixtures/compile_body_order" main.iyi
}
body_traits_port() {
  prelude_port body_traits "$REPO/bench/fixtures/compile_body_traits" main.iyi
}
# What the arguments of an include, an extend or a superclass name.
include_names_port() {
  prelude_port include_names "$REPO/bench/fixtures/compile_include_names" main.iyi
}
# Class methods of a generic module.
generic_module_methods_port() {
  prelude_port generic_module_methods "$REPO/bench/fixtures/compile_generic_module_methods" main.iyi
}
# A macro of a generic type, called in a class method of an instance.
generic_macros_port() {
  prelude_port generic_macros "$REPO/bench/fixtures/compile_generic_macros" main.iyi
}
# Macro code of a generic type: what its parameters are inside a written type, and all ancestors.
macro_bound_names_port() {
  prelude_port macro_bound_names "$REPO/bench/fixtures/compile_macro_bound_names" main.iyi
}
# A macro is seen where it is imported.
macro_import_scope_port() {
  prelude_port macro_import_scope "$REPO/bench/fixtures/compile_macro_import_scope" main.iyi
}
# A type parameter of the name of a constant.
constant_and_parameter_port() {
  prelude_port constant_and_parameter "$REPO/bench/fixtures/compile_constant_and_parameter" main.iyi
}
# `super` in a def of a module a class extends. Hosted prints a type parameter for an argument, so the port is held to what the
# program says.
extended_super_port() {
  prelude_port extended_super "$REPO/bench/fixtures/compile_extended_super" main.iyi
}
# The class object of a generic class or of one below it, in one local.
class_object_hierarchy_port() {
  prelude_port class_object_hierarchy "$REPO/bench/fixtures/compile_class_object_hierarchy" main.iyi
}
# What a class method and a macro say of a class object of a hierarchy, and the names of what holds a union with such a class.
class_object_facts_port() {
  prelude_port class_object_facts "$REPO/bench/fixtures/compile_class_object_facts" main.iyi
}
# Blocks that only leave, where the def says what its block answers.
block_leaves_port() {
  prelude_port block_leaves "$REPO/bench/fixtures/compile_block_leaves" main.iyi
}
# A block hands on what its last turn left in a variable around it.
block_last_turn_port() {
  prelude_port block_last_turn "$REPO/bench/fixtures/compile_block_last_turn" main.iyi
}
# A closure made in a block that is typed ahead of its call reads what the block's last turn left.
block_kept_procs_port() {
  prelude_port block_kept_procs "$REPO/bench/fixtures/compile_block_kept_procs" main.iyi
}
# One call reaches a def that keeps its block and one that yields to it.
kept_and_yielded_port() {
  prelude_port kept_and_yielded "$REPO/bench/fixtures/compile_kept_and_yielded" main.iyi
}
# The jumps, loops and closures of such a block. The shipped compiler gives none of it: the answers are written down.
kept_and_yielded_own_port() {
  cp "$REPO/bench/fixtures/compile_kept_and_yielded/own.txt" "$WORK/out_cr_kept_and_yielded_own.txt"
  prelude_port kept_and_yielded_own "$REPO/bench/fixtures/compile_kept_and_yielded" own.iyi
}
# A symbol written against a union is the enum's member, as a default and as what an assignment gives.
symbol_member_port() {
  prelude_port symbol_member "$REPO/bench/fixtures/compile_symbol_member" main.iyi
}
# What a kept block gives is any class of the hierarchy.
kept_block_class_port() {
  prelude_port kept_block_class "$REPO/bench/fixtures/compile_kept_block_class" main.iyi
}
# A copied def is typed for what each call gives it.
struct_family_port() {
  prelude_port struct_family "$REPO/bench/fixtures/compile_struct_family" main.iyi
}
# The arm of a def that goes on to `super`, for one type of a union.
super_union_port() {
  prelude_port super_union "$REPO/bench/fixtures/compile_super_union" main.iyi
}
# The values of a generic class's fields, with no `initialize`, name what their own file imports.
generic_field_values_port() {
  prelude_port generic_field_values "$REPO/bench/fixtures/compile_generic_field_values" main.iyi
}
# `{% for %}` over the type of a tuple and of a named tuple.
macro_tuple_types_port() {
  prelude_port macro_tuple_types "$REPO/bench/fixtures/compile_macro_tuple_types" main.iyi
}
# A def that expands without end in three calls beside each other: told as the shipped compiler tells it, and at once. A
# compiler that follows each of them takes gigabytes and never ends, so the clock ends it.
endless_blocks_port() {
  local log="$WORK/iyi_endless_blocks" rc=0
  rm -f "$log$EXE"
  (cd "$REPO/bench/fixtures/compile_endless_blocks" && bounded_run 25 "$COMPILE" "$log" main.iyi -o "$WORK_NATIVE/iyi_endless_blocks$EXE" --target "$PORT_TARGET" --prelude) || rc=$?
  if [ "$rc" -ne 0 ]; then
    printf '%s\n' "endless_blocks is not told in 25 seconds" > "$WORK/why"
    return 1
  fi
  cat "$log.out" "$log.err" > "$log.log"
  [ "$(cat "$log.status")" -eq 1 ] && [ ! -e "$log$EXE" ] && [ "$(port_message "$log.log")" = "$(cat "$WORK/msg_cr_endless_blocks.txt")" ] && return 0
  printf '%s\n' "endless_blocks is told otherwise: $(port_message "$log.log") (the shipped compiler: $(cat "$WORK/msg_cr_endless_blocks.txt"))" > "$WORK/why"
  return 1
}
# Variables and initialisers that included modules bring.
include_paths_port() {
  prelude_port include_paths "$REPO/bench/fixtures/compile_include_paths" main.iyi
}
# Who holds a class variable.
class_var_holder_port() {
  prelude_port class_var_holder "$REPO/bench/fixtures/compile_class_var_holder" main.iyi
}
# A generic module included twice, with two arguments.
module_twice_port() {
  prelude_port module_twice "$REPO/bench/fixtures/compile_module_twice" main.iyi
}
# A Float32 literal given to a Float64 parameter.
float32_literal_wide_port() {
  prelude_port float32_literal_wide "$REPO/bench/fixtures/compile_float32_literal_wide" main.iyi
}
# A block's body a macro writes back.
print_expression_port() {
  prelude_port print_expression "$REPO/bench/fixtures/compile_print_expression" main.iyi
}
# A macro asks a parameter's written type what it is.
macro_written_types_port() {
  prelude_port macro_written_types "$REPO/bench/fixtures/compile_macro_written_types" main.iyi
}
# A package whose file imports a module nested in it is reached by its import.
import_reach_port() {
  prelude_port import_reach "$REPO/bench/fixtures/compile_import_reach" main.iyi
}
# A derive's own `{% if %}` reads the defs the derive wrote above it.
derive_reads_defs_port() {
  prelude_port derive_reads_defs "$REPO/bench/fixtures/compile_derive_reads_defs" main.iyi
}
# A class in a union stands for the classes below it where the union is an element, a value or a field.
union_member_virtual_port() {
  prelude_port union_member_virtual "$REPO/bench/fixtures/compile_union_member_virtual" main.iyi
}
# A failed cast says the same on both sides: its message names the type as written. A nilable value's cast names
# what it may be on both, though the shipped compiler names the union and the port the object's class.
cast_failure_port() {
  local side
  (cd "$REPO/bench/fixtures/compile_cast_failure" && "$COMPILE" main.iyi -o "$WORK_NATIVE/iyi_cast_failure$EXE" --target "$PORT_TARGET" --prelude) > "$WORK/iyi_cast_failure.log" 2>&1 || {
    printf '%s\n' "cast_failure is refused: $(port_message "$WORK/iyi_cast_failure.log")" > "$WORK/why"
    return 1
  }
  "$WORK/iyi_cast_failure$EXE" > /dev/null 2> "$WORK/iyi_cast_failure.err"
  side=$(grep -o 'Cast from .* failed' "$WORK/iyi_cast_failure.err")
  [ "$side" = "Cast from Line to Round failed" ] || {
    printf '%s\n' "the port's failed cast says: $(head -1 "$WORK/iyi_cast_failure.err")" > "$WORK/why"
    return 1
  }
  (cd "$REPO/bench/fixtures/compile_cast_failure" && "$IYI" build -o "$WORK_NATIVE/cr_cast_nilable$EXE" nilable.iyi) > "$WORK/cr_cast_nilable.log" 2>&1 || {
    printf '%s\n' "the shipped compiler does not build nilable.iyi: $(tail -n 5 "$WORK/cr_cast_nilable.log")" > "$WORK/why"
    return 1
  }
  "$WORK/cr_cast_nilable$EXE" > /dev/null 2> "$WORK/cr_cast_nilable.err"
  side=$(grep -o 'Cast from .* failed' "$WORK/cr_cast_nilable.err")
  [ "$side" = "Cast from (GB(Int32) | GB(T) | GB(UInt8) | GD(UInt8)) to GD(UInt8) failed" ] || {
    printf '%s\n' "the shipped build's nilable cast says: $(head -1 "$WORK/cr_cast_nilable.err")" > "$WORK/why"
    return 1
  }
  (cd "$REPO/bench/fixtures/compile_cast_failure" && "$COMPILE" nilable.iyi -o "$WORK_NATIVE/iyi_cast_nilable$EXE" --target "$PORT_TARGET" --prelude) > "$WORK/iyi_cast_nilable.log" 2>&1 || {
    printf '%s\n' "nilable.iyi is refused: $(port_message "$WORK/iyi_cast_nilable.log")" > "$WORK/why"
    return 1
  }
  "$WORK/iyi_cast_nilable$EXE" > /dev/null 2> "$WORK/iyi_cast_nilable.err"
  side=$(grep -o 'Cast from .* failed' "$WORK/iyi_cast_nilable.err")
  [ "$side" = "Cast from GB(Int32) to GD(UInt8) failed" ] && return 0
  printf '%s\n' "the port's nilable cast says: $(head -1 "$WORK/iyi_cast_nilable.err")" > "$WORK/why"
  return 1
}
# A module in a union stands for its includers, one made after the call was typed too.
module_union_late_port() {
  prelude_port module_union_late "$REPO/bench/fixtures/compile_module_union_late" main.iyi
}
# A variable enters a loop with what the last pass over the body leaves, not what an earlier one did as well.
loop_shrinking_port() {
  prelude_port loop_shrinking "$REPO/bench/fixtures/compile_loop_shrinking" main.iyi
}
# A class variable whose value is wider than 128 bytes is copied in memory.
class_var_wide_port() {
  prelude_port class_var_wide "$REPO/bench/fixtures/compile_class_var_wide" main.iyi
}
# A union of a generic and its free variable binds the variable by the alternative that takes the argument.
union_free_var_port() {
  prelude_port union_free_var "$REPO/bench/fixtures/compile_union_free_var" main.iyi
}
# A `break` with a value gives a `while` its value.
while_break_value_port() {
  prelude_port while_break_value "$REPO/bench/fixtures/compile_while_break_value" main.iyi
}
# `self` as the answer of a class method called on a class only the run knows, and the class of a class.
metaclass_self_port() {
  prelude_port metaclass_self "$REPO/bench/fixtures/compile_metaclass_self" main.iyi
}
# `super` with named arguments that several overloads take.
super_named_port() {
  prelude_port super_named "$REPO/bench/fixtures/compile_super_named" main.iyi
}
# A tuple read out of a union that holds a wider one, and a nilable proc put in a union.
union_tuple_cast_port() {
  prelude_port union_tuple_cast "$REPO/bench/fixtures/compile_union_tuple_cast" main.iyi
}
# A generic written with a wider argument takes a narrower instance, alone, in a union and through an alias.
generic_members_port() {
  prelude_port generic_members "$REPO/bench/fixtures/compile_generic_members" main.iyi
}
# A def written again takes the first one's place. The shipped compiler keeps both where a union or a splat is written.
defs_alike_port() {
  cp "$REPO/bench/fixtures/compile_defs_alike/main.expected" "$WORK/out_cr_defs_alike.txt"
  prelude_port defs_alike "$REPO/bench/fixtures/compile_defs_alike" main.iyi
}
# Which of two overloads that both take the argument runs.
overload_order_port() {
  prelude_port overload_order "$REPO/bench/fixtures/compile_overload_order" main.iyi
}
# A union written as the restriction of a named, splatted or double splatted parameter takes its alternatives alone.
restriction_kinds_port() {
  prelude_port restriction_kinds "$REPO/bench/fixtures/compile_restriction_kinds" main.iyi
}
# A call in a loop that an earlier typing of the body dispatched over more types.
loop_redispatch_port() {
  prelude_port loop_redispatch "$REPO/bench/fixtures/compile_loop_redispatch" main.iyi
}
# A type test takes a generic instance made after the def was typed. The shipped compiler misses it and can crash, so the port is
# held to the written answer.
late_narrowing_port() {
  printf 'tagged Marked(Char)\nplain Cell(Char)\nplain Ring\ntagged Round\ntagged Spot\nplain Nil\nmarked Marked(Bool)\ncell\nspot\nmark Marked(Char)\nbare Cell(Char)\nbare Int32\n' > "$WORK/out_cr_late_narrowing.txt"
  prelude_port late_narrowing "$REPO/bench/fixtures/compile_late_narrowing" main.iyi && typed_once_port compile_late_narrowing
}
# The locals of an instance variable's initializer that a proc in it closes over: hosted's compiler dies on one.
initializer_closures_port() {
  printf '5\n0\n0\n11\n12\n22\n24\n5\n8\n9\n0\n0\n11\n22\n5\n0\n0\n11\n12\n22\n24\n5\n8\n9\n0\n0\n11\n22\n' > "$WORK/out_cr_initializer_closures.txt"
  prelude_port initializer_closures "$REPO/bench/fixtures/compile_initializer_closures" main.iyi
}
# A test of a variable says nothing of what the other side of its `&&` or `||` assigned to it. The shipped compiler keeps it.
assigned_tests_port() {
  cp "$REPO/bench/fixtures/compile_assigned_tests/main.expected" "$WORK/out_cr_assigned_tests.txt"
  prelude_port assigned_tests "$REPO/bench/fixtures/compile_assigned_tests" main.iyi
}
# An `if` that ends in code the type tests left unreachable ends the flow.
dead_ends_port() {
  prelude_port dead_ends "$REPO/bench/fixtures/compile_dead_ends" main.iyi
}
# What ends its own flow and not the caller's: a program each, since one call that is noticed types the whole program again.
dead_end_port() { prelude_port "dead_end_$1" "$REPO/bench/fixtures/compile_dead_ends" "$1.iyi"; }
dead_end_call_port() { dead_end_port call; }
dead_end_block_port() { dead_end_port block; }
# A block in unreachable code that reads a variable a closure writes.
dead_block_closured_port() {
  prelude_port dead_block_closured "$REPO/bench/fixtures/compile_dead_block_closured" main.iyi
}
# A closure made in a yielded block is typed with what the block leaves its variables.
block_closures_port() {
  prelude_port block_closures "$REPO/bench/fixtures/compile_block_closures" main.iyi
}
# What a write after a proc was made leaves of the variable, by the port's own answers: `typeof(-> { v })` counts a later write.
closure_carried_port() {
  cp "$REPO/bench/fixtures/compile_closure_carried/main.expected" "$WORK/out_cr_closure_carried.txt"
  prelude_port closure_carried "$REPO/bench/fixtures/compile_closure_carried" main.iyi
}
# Programs the shipped compiler builds that the port refused: by a fault of its own, by a cast of a variable a closure
# writes, by a second declaration of a name a block declares.
own_faults_port() {
  prelude_port own_faults "$REPO/bench/fixtures/compile_own_faults" main.iyi
}
# A closure's read of a variable takes what is assigned after the closure is made. The shipped compiler reads the memory as the
# type the variable had before.
late_closure_reads_port() {
  cp "$REPO/bench/fixtures/compile_late_closure_reads/main.expected" "$WORK/out_cr_late_closure_reads.txt"
  printf '%s\n' "undefined method 'size' for Nil (compile-time type is (String | Nil))" > "$WORK/msg_cr_late_closure_refused.txt"
  prelude_port late_closure_reads "$REPO/bench/fixtures/compile_late_closure_reads" main.iyi \
    && refusal_port late_closure_refused "$REPO/bench/fixtures/compile_late_closure_reads" refused.iyi prelude || return 1
  (cd "$REPO/bench/fixtures/compile_late_closure_reads" && "$COMPILE" refused.iyi -o "$WORK_NATIVE/iyi_late_closure_hint$EXE" --target "$PORT_TARGET" --prelude --hosted-errors --no-color) > "$WORK/iyi_late_closure_hint.log" 2>&1 || true
  # What it advises is in advised.iyi, which prints the same at both tiers.
  if grep -q '^line can be nil here: the closure reads it when it runs, .* Make the closure in a def that takes `line`, .* not in a `while`' "$WORK/iyi_late_closure_hint.log"; then
    cp "$REPO/bench/fixtures/compile_late_closure_reads/advised.expected" "$WORK/out_cr_late_closure_advised.txt"
    prelude_port late_closure_advised "$REPO/bench/fixtures/compile_late_closure_reads" advised.iyi \
      && prelude_port late_closure_advised "$REPO/bench/fixtures/compile_late_closure_reads" advised.iyi --release
    return
  fi
  printf '%s\n' "the refusal does not say why line can be nil: $(cat "$WORK/iyi_late_closure_hint.log")" > "$WORK/why"
  return 1
}
# A block the standard library runs before the call returns reads what the loop's variable holds there, as the shipped build
# says at both tiers. Any other block that may outlive its call reads every later value, and is refused for the nil.
passing_blocks_port() {
  local dir="$REPO/bench/fixtures/compile_late_closure_reads" name
  prelude_shipped passing_blocks "$dir" passing.iyi || { set_why "the shipped compiler does not build or run passing.iyi"; return 1; }
  prelude_port passing_blocks "$dir" passing.iyi && prelude_port passing_blocks "$dir" passing.iyi --release || return 1
  # Nor does a literal called where it is written.
  prelude_shipped called_literals "$dir" called.iyi && prelude_port called_literals "$dir" called.iyi || return 1
  for name in kept_own kept_shared kept_listed kept_union kept_inside kept_task called_inside called_answer called_other; do
    printf '%s\n' "undefined method 'size' for Nil (compile-time type is (String | Nil))" > "$WORK/msg_cr_$name.txt"
    refusal_port "$name" "$dir" "$name.iyi" prelude || return 1
  done
}
# The compile tool, ended after 300 s: a broken copy that takes one name's place for another's goes where the names' addresses lead
# it, and on some runs round and round (Windows, CI run 52355558895).
ending_compile() {
  "$PY" -c '
import subprocess, sys
try:
    sys.exit(subprocess.run(sys.argv[2:], stdin=subprocess.DEVNULL, timeout=int(sys.argv[1])).returncode)
except subprocess.TimeoutExpired:
    sys.exit(f"iyi-compile-native: bodies: the compiler did not end within {sys.argv[1]} s")' 300 "$ENDING_TOOL" "$@"
}
# Whose a local is: what the text says, at both tiers. The shipped compiler refuses some of these forms, dies in others and prints
# nil in more, so main.txt is written by hand.
branch_names_port() {
  local dir="$REPO/bench/fixtures/compile_branch_names" ENDING_TOOL="$COMPILE" COMPILE=ending_compile
  cp "$dir/main.txt" "$WORK/out_cr_branch_names.txt"
  prelude_port branch_names "$dir" main.iyi && prelude_port branch_names "$dir" main.iyi --release || return 1
  printf '%s\n' "read before assignment to local variable 'x'" > "$WORK/msg_cr_branch_unset.txt"
  printf '%s\n' "variable 'x' already declared" > "$WORK/msg_cr_branch_declared.txt"
  refusal_port branch_unset "$dir" unset.iyi prelude && refusal_port branch_declared "$dir" declared.iyi prelude
}
# `out x` defines a local of the type C writes and of no other, whose the text says it is.
out_locals_port() {
  local dir="$REPO/bench/fixtures/compile_out_locals"
  prelude_shipped out_locals "$dir" main.iyi || { set_why "the shipped compiler does not build or run compile_out_locals"; return 1; }
  prelude_port out_locals "$dir" main.iyi || return 1
  printf '%s\n' "type must be Int32, not (Int32 | Nil)" > "$WORK/msg_cr_out_unset.txt"
  printf '%s\n' "type must be Int32, not (Int32 | String)" > "$WORK/msg_cr_out_widened.txt"
  printf '%s\n' 'variable '"'x'"' is already defined, `out` must be used to define a variable, use another name' > "$WORK/msg_cr_out_again.txt"
  refusal_port out_unset "$dir" unset.iyi prelude && refusal_port out_widened "$dir" widened.iyi prelude && refusal_port out_again "$dir" again.iyi prelude
}
# A block or proc literal written in a loop is in no loop of its own.
loop_captures_port() {
  prelude_port loop_captures "$REPO/bench/fixtures/compile_loop_captures" main.iyi
}
# A `defer` a macro writes covers the rest of the scope the macro stands in, at both tiers.
macro_defer_port() {
  prelude_port macro_defer "$REPO/bench/fixtures/compile_macro_defer" main.iyi && prelude_port macro_defer "$REPO/bench/fixtures/compile_macro_defer" main.iyi --release
}
# What a macro in an enum's body writes are members.
enum_macro_members_port() {
  prelude_port enum_macro_members "$REPO/bench/fixtures/compile_enum_macro_members" main.iyi
}
# A generic module a class extends, and a module the program extends.
extend_generic_port() {
  prelude_port extend_generic "$REPO/bench/fixtures/compile_extend_generic" main.iyi
}
# A trait that requires another at a type, or at its own parameter.
generic_supertraits_port() {
  prelude_port generic_supertraits "$REPO/bench/fixtures/compile_generic_supertraits" main.iyi
}
# A C struct that includes another, and one whose fields a macro writes.
c_struct_bodies_port() {
  prelude_port c_struct_bodies "$REPO/bench/fixtures/compile_c_struct_bodies" main.iyi
}
# A constant that is nil.
nil_constants_port() {
  prelude_port nil_constants "$REPO/bench/fixtures/compile_nil_constants" main.iyi
}
# A module and a trait reopened through an alias.
alias_reopened_port() {
  prelude_port alias_reopened "$REPO/bench/fixtures/compile_alias_reopened" main.iyi
}
# A type's ancestors and annotations, a node's place and an argument written {{ }}, in macro code.
macro_type_facts_port() {
  prelude_port macro_type_facts "$REPO/bench/fixtures/compile_macro_type_facts" main.iyi
}
# A constant declared with a type.
typed_constants_port() {
  prelude_port typed_constants "$REPO/bench/fixtures/compile_typed_constants" main.iyi
}
# Declarations and calls a macro is given and writes again.
macro_rewritten_port() {
  prelude_port macro_rewritten "$REPO/bench/fixtures/compile_macro_rewritten" main.iyi
}
# A call a macro is given and does not write.
macro_argument_dropped_port() {
  prelude_port macro_argument_dropped "$REPO/bench/fixtures/compile_macro_argument_dropped" main.iyi
}
# Macro code that names the parameters of a generic module, trait or superclass.
macro_parameters_port() {
  prelude_port macro_parameters "$REPO/bench/fixtures/compile_macro_parameters" main.iyi
}
# A type's body that is one macro site, under a type with hooks.
hooked_macro_bodies_port() {
  prelude_port hooked_macro_bodies "$REPO/bench/fixtures/compile_hooked_macro_bodies" main.iyi
}
# `sizeof`, `alignof` and `is_a?` of a kind of node in macro code.
macro_type_layout_port() {
  prelude_port macro_type_layout "$REPO/bench/fixtures/compile_macro_type_layout" main.iyi
}
# A macro parameter with an external name.
macro_external_names_port() {
  prelude_port macro_external_names "$REPO/bench/fixtures/compile_macro_external_names" main.iyi
}
# An annotation before a trait, an impl or a module belongs to the type.
impl_annotations_port() {
  prelude_port impl_annotations "$REPO/bench/fixtures/compile_impl_annotations" main.iyi
}
# `it` in an arm of a case is that case's subject, not the subject of the case around it.
case_it_port() {
  prelude_port case_it "$REPO/bench/fixtures/compile_case_it" main.iyi && prelude_port case_it "$REPO/bench/fixtures/compile_case_it" main.iyi --release
}
# An overload that takes some members of a union reads the free variable its match bound.
union_members_free_port() {
  prelude_port union_members_free "$REPO/bench/fixtures/compile_union_members_free" main.iyi
}
# The primitives of a union of pointers.
pointer_union_port() {
  prelude_port pointer_union "$REPO/bench/fixtures/compile_pointer_union" main.iyi
}
# Code the typing took for dead and the program reaches panics with the shipped compiler's words, once in each task.
untyped_reached_port() {
  prelude_port untyped_reached "$REPO/bench/fixtures/compile_untyped_reached" main.iyi || return 1
  "$WORK/iyi_untyped_reached$EXE" > /dev/null 2> "$WORK/iyi_untyped_reached.err"
  grep -o "can't execute .*" "$WORK/iyi_untyped_reached.err" | tr -d '\r' > "$WORK/iyi_untyped_reached.said"
  cmp -s "$WORK/iyi_untyped_reached.said" "$WORK/cr_untyped_reached.said" && return 0
  printf '%s\n' "the port's panics say: $(tr '\n' ' ' < "$WORK/iyi_untyped_reached.said")" > "$WORK/why"
  return 1
}
# A thread-local class variable starts on every thread with its first value. The shipped compiler gives it to the first alone.
thread_local_start_port() {
  cp "$REPO/bench/fixtures/compile_thread_local_start/main.expected" "$WORK/out_cr_thread_local_start.txt"
  prelude_port thread_local_start "$REPO/bench/fixtures/compile_thread_local_start" main.iyi
}
# A pointer to a class variable points at the value the program left there: its first value is made once. The shipped compiler
# makes it again at a `pointerof`, so the port is held to the written answer.
class_var_pointer_port() {
  printf 'made 8\n23\n23\n38\n38\n' > "$WORK/out_cr_class_var_pointer.txt"
  prelude_port class_var_pointer "$REPO/bench/fixtures/compile_class_var_pointer" main.iyi
}
# A def that says `: Nil` answers nil where no `break` is taken. The shipped compiler takes what it ends in where that has the
# `break`'s type: its wrong answer is held beside the right one, and when it mends this the two need no telling apart.
nil_answer_apart_port() {
  prelude_shipped nil_answer_apart "$REPO/bench/fixtures/compile_nil_answer" hosted_apart.iyi || return 1
  printf '300\n1\n7\n30\n3\n' | cmp -s - "$WORK/out_cr_nil_answer_apart.txt" || {
    printf '%s\n' "the shipped compiler no longer answers 300 1 7 30 3 for hosted_apart.iyi: $(tr '\n' ' ' < "$WORK/out_cr_nil_answer_apart.txt")" > "$WORK/why"
    return 1
  }
  printf 'nil\nnil\nnil\n30\nnil\n' > "$WORK/out_cr_nil_answer_apart.txt"
  prelude_port nil_answer_apart "$REPO/bench/fixtures/compile_nil_answer" hosted_apart.iyi
}
# Constants whose first value may need the constant itself. Where it does, the program ends in a panic that names the two: the
# shipped compiler reads the zero or the null that is there, so the port is held to the written answer.
constant_cycle_port() {
  local fixtures="$REPO/bench/fixtures/compile_constant_cycle" name rc want
  for name in main tasks two itself in_task beside class_var between; do
    rm -f "$WORK/iyi_cycle_$name$EXE"
    (cd "$fixtures" && "$COMPILE" "$name.iyi" -o "$WORK_NATIVE/iyi_cycle_$name$EXE" --target "$PORT_TARGET" --prelude) > "$WORK/iyi_cycle_$name.log" 2>&1 || {
      printf '%s\n' "$name is refused: $(port_message "$WORK/iyi_cycle_$name.log")" > "$WORK/why"
      return 1
    }
    # A compiler that lets a task wait for its maker leaves the program waiting for good. Not GNU timeout, whose signal to
    # a native program on Windows ends the step's shell with it (bench/end_process.sh).
    rc=0
    bounded_run 20 "$WORK/iyi_cycle_$name$EXE" "$WORK/iyi_cycle_$name" || rc=$?
    if [ "$rc" -ne 0 ]; then
      printf '%s\n' "$name did not end within 20 s, or did not start, and said: $(cat "$WORK/iyi_cycle_$name.out" 2>/dev/null)" > "$WORK/why"
      return 1
    fi
    rc="$(cat "$WORK/iyi_cycle_$name.status")"
    want=1
    case "$name" in
      main | tasks) want=0 ;;
      *) head -n 1 "$WORK/iyi_cycle_$name.err" >> "$WORK/iyi_cycle_$name.out" ;;
    esac
    tr -d '\r' < "$WORK/iyi_cycle_$name.out" > "$WORK/iyi_cycle_$name.said"
    if [ "$rc" -ne "$want" ] || ! cmp -s "$WORK/iyi_cycle_$name.said" "$fixtures/$name.expected"; then
      printf '%s\n' "$name ended with rc=$rc and said: $(cat "$WORK/iyi_cycle_$name.said")" > "$WORK/why"
      return 1
    fi
  done
}
# What a macro writes from within a block reaches the `defer` around it.
macro_block_writes_port() {
  prelude_port macro_block_writes "$REPO/bench/fixtures/compile_macro_block_writes" main.iyi
}
# The locals of a constant's value, of the one a class or an instance variable begins with and of a `typeof` are no variables the
# program's closures share. The shipped compiler stops at the fixture's `K`, so the port is held to the written answer.
initializer_names_port() {
  cp "$REPO/bench/fixtures/compile_initializer_names/main.txt" "$WORK/out_cr_initializer_names.txt"
  prelude_port initializer_names "$REPO/bench/fixtures/compile_initializer_names" main.iyi
}
# What a cleanup wrote is there where a `next` or a `break` left its scope. The shipped compiler reads the local as the scope had
# left it, so the port is held to the written answer.
defer_jumps_port() {
  cp "$REPO/bench/fixtures/compile_defer_jumps/main.txt" "$WORK/out_cr_defer_jumps.txt"
  prelude_port defer_jumps "$REPO/bench/fixtures/compile_defer_jumps" main.iyi
}
# What a turn of a `while` leaves in a local first bound in it is there in the next turn. The shipped compiler types a read of
# it without that and reads the wrong memory, so the port is held to what it answers with each local declared before its loop,
# and where the local is another one by the text, or a `next` leaves the turn, to the written answer.
kept_turns_port() {
  local fixtures="$REPO/bench/fixtures/compile_kept_turns" name
  mkdir -p "$WORK/kept_turns"
  awk '{ if ($0 == "  k = 0") print "  late = nil"; print }' "$fixtures/main.iyi" > "$WORK/kept_turns/declared.iyi"
  prelude_shipped kept_turns "$WORK/kept_turns" declared.iyi || { set_why "the shipped compiler does not build or run the declared form"; return 1; }
  prelude_port kept_turns "$fixtures" main.iyi || return 1
  for name in by_text drawn_139 drawn_1724; do
    cp "$fixtures/$name.txt" "$WORK/out_cr_kept_$name.txt"
    prelude_port "kept_$name" "$fixtures" "$name.iyi" || return 1
  done
  # The shipped compiler's wrong answer, beside the right one: when it mends this, the two need no telling apart.
  prelude_shipped kept_apart "$fixtures" hosted_apart.iyi || return 1
  printf '(String | Nil)\n(String | Nil)\n' | cmp -s - "$WORK/out_cr_kept_apart.txt" || {
    printf '%s\n' "the shipped compiler no longer answers (String | Nil) for hosted_apart.iyi: $(cat "$WORK/out_cr_kept_apart.txt")" > "$WORK/why"
    return 1
  }
  printf '(Int32 | String | Nil)\n(Int32 | String | Nil)\n' > "$WORK/out_cr_kept_apart.txt"
  prelude_port kept_apart "$fixtures" hosted_apart.iyi
}
# refusal_typings FIXTURE LIMIT: the port refuses the program with hosted's error lines, having typed it at most LIMIT times.
refusal_typings_port() {
  local fixture=$1 limit=$2 runs tag
  tag=$(basename "$fixture" .iyi)
  rm -f "$WORK/typings$EXE"
  "$IYI" build -o "$WORK_NATIVE/typings_cr$EXE" "$REPO_NATIVE/$fixture" > "$WORK/typings_cr.log" 2>&1 && { set_why "the shipped compiler builds $tag"; return 1; }
  "$COMPILE" "$REPO_NATIVE/$fixture" -o "$WORK_NATIVE/typings$EXE" --target "$PORT_TARGET" --prelude --probe-phase > "$WORK/typings.log" 2>&1
  [ ! -e "$WORK/typings$EXE" ] || { set_why "$tag was built, hosted refuses it"; return 1; }
  probe_errors_lines hosted "$WORK/typings_cr.log" > "$WORK/typings_hosted.txt"
  probe_errors_lines port "$WORK/typings.log" > "$WORK/typings_port.txt"
  if [ ! -s "$WORK/typings_hosted.txt" ] || ! cmp -s "$WORK/typings_hosted.txt" "$WORK/typings_port.txt"; then
    set_why "$tag is refused with $(tr '\n' '|' < "$WORK/typings_port.txt"), hosted says $(tr '\n' '|' < "$WORK/typings_hosted.txt")"
    return 1
  fi
  runs=$(grep -c '^\[phase\] bodies: start' "$WORK/typings.log" || true)
  if [ "$runs" -gt "$limit" ]; then
    set_why "$tag was typed $runs times before it was refused, $limit at most"
    return 1
  fi
  return 0
}
# A def that does not type, beside a call through a base with a generic subclass: that call typed again with the instance made
# first is one more typing, and the def's error is known at the first.
refusal_typed_once_port() {
  refusal_typings_port bench/fixtures/compile_refusal_once_refused.iyi 1
}
refusal_typed_twice_port() {
  refusal_typings_port bench/fixtures/compile_refusal_late_refused.iyi 2
}
# The program's own error is told at the first typing although calls on a generic class stand before it and an instance is made
# after: it uses no answer of theirs. refusal_typed_apart_port [NAME...]: all of compile_late_apart, or those.
APART="answered beside block made missing typed"
refusal_typed_apart_port() {
  local name
  for name in ${*:-$APART}; do
    refusal_typings_port "bench/fixtures/compile_late_apart/${name}_refused.iyi" 1 || return 1
  done
}
# A def refused for want of a generic instance is no error, whatever way the answer it was refused for came.
LATE_ROUTES="receiver locals argument around parameter handed captured overload typed several"
late_answers_port() {
  local route
  for route in ${*:-$LATE_ROUTES}; do
    prelude_port "late_$route" "$REPO/bench/fixtures/compile_late_answers" "$route.iyi" || return 1
  done
}
# Nor is a def refused for an answer that takes one more type with an instance made later: where the def is typed first the one
# instance there is gives Int32, and the call it is refused for needs Int32 | String. Hosted refuses these programs.
GROWN_ROUTES="typed several around handed captured locals overload"
late_grown_port() {
  local route
  for route in ${*:-$GROWN_ROUTES}; do
    printf '1 2\na 2\n1 b\na b\n' > "$WORK/out_cr_grown_$route.txt"
    prelude_port "grown_$route" "$REPO/bench/fixtures/compile_late_grown" "$route.iyi" || return 1
  done
}
# What a spawn may not take, in a program that types: a build would lower it as it was typed, so it is not typed once more
# than one that is built, which the variable a block assigns has typed twice here.
refusal_spawn_port() {
  refusal_typings_port bench/fixtures/compile_refusal_spawn_refused.iyi 2
}
# Thirty defs that call one that does not type are typed in the one run hosted takes, not in one run for each.
probe_loop_port() {
  refusal_typings_port bench/fixtures/compile_probe_loop.iyi 1
}
# A def whose typing raises ends neither the run nor what the defs after it say.
probe_raise_port() {
  refusal_typings_port bench/fixtures/compile_probe_raise_refused.iyi 1
}
# What a refused program costs does not grow with the defs that do not type: twenty of them, beside a call whose instances
# are made late, take the two typings one takes.
probe_many_port() {
  refusal_typings_port bench/fixtures/compile_probe_many_refused.iyi 2
}
# The program compile_probe_many_refused stands for, at a size whose typing is most of the heap: the fixture and 1,200 classes
# with a few defs each. Without the fixture's last line nothing makes an instance late and the program is typed once.
write_probe_memory() {
  awk 'BEGIN {
    for (i = 0; i < 1200; i++) {
      printf "class Item%d\n  getter id : Int32\n  getter name : String\n  getter tags : Array(String)\n\n", i
      printf "  def initialize(@id : Int32, @name : String, @tags : Array(String))\n  end\n\n"
      printf "  def label : String\n    \"#{@name} (#{@id})\"\n  end\n\n"
      printf "  def score(weights : Hash(String, Int32)) : Int32\n    total = 0\n    @tags.each do |tag|\n      if weight = weights[tag]?\n        total += weight\n      end\n    end\n    total\n  end\nend\n\n"
      printf "def best%d(items : Array(Item%d), weights : Hash(String, Int32)) : Item%d?\n  top : Item%d? = nil\n  most = -1\n", i, i, i, i
      printf "  items.each do |item|\n    score = item.score(weights)\n    if score > most\n      most = score\n      top = item\n    end\n  end\n  top\nend\n\n"
    }
  }'
  if [ "$1" = late ]; then cat "$REPO/bench/fixtures/compile_probe_many_refused.iyi"
  else sed '/^def show/,/^end/d; $d' "$REPO/bench/fixtures/compile_probe_many_refused.iyi"; fi
}
# The first of two typings is garbage when the second starts, and its memory is collected before it: the peak is near that
# of one typing (1.1 times it; 2.1 times it when the first is left standing). The collector's growth is held at 200 for this:
# the compile's own lets so much garbage stand beside a small live set that the second peak was 1.6 times the first.
probe_memory_port() {
  local kind runs once twice
  for kind in plain late; do
    write_probe_memory "$kind" > "$WORK/probe_memory_$kind.iyi"
    IYI_GC_GROWTH=200 /usr/bin/time -f '%M' -o "$WORK/probe_memory_$kind.peak" "$COMPILE" "$WORK_NATIVE/probe_memory_$kind.iyi" -o "$WORK_NATIVE/probe_memory$EXE" --target "$PORT_TARGET" --prelude --probe-phase > "$WORK/probe_memory_$kind.log" 2>&1
    grep -q '^20 errors, one per definition' "$WORK/probe_memory_$kind.log" || { set_why "the $kind program is not refused with its twenty errors"; return 1; }
  done
  runs=$(grep -c '^\[phase\] bodies: start' "$WORK/probe_memory_late.log" || true)
  [ "$runs" = 2 ] || { set_why "the late program was typed $runs times, not twice: nothing is measured"; return 1; }
  once=$(tail -n 1 "$WORK/probe_memory_plain.peak")
  twice=$(tail -n 1 "$WORK/probe_memory_late.peak")
  if [ $((twice * 10)) -gt $((once * 18)) ]; then
    set_why "two typings peaked at $twice KB, one at $once KB"
    return 1
  fi
  return 0
}
# A proc literal in a class method of a generic class called on the generic itself calls a sibling class method.
generic_meta_proc_port() {
  prelude_port generic_meta_proc "$REPO/bench/fixtures/compile_generic_meta_proc" main.iyi
}
# A class with subclasses is its virtual type in a block's input and in a generic's arguments written under free variables.
virtual_args_port() {
  prelude_port virtual_args "$REPO/bench/fixtures/compile_virtual_args" main.iyi
}
# A free variable under `.class` is bound by a named argument.
free_metaclass_named_port() {
  prelude_port free_metaclass_named "$REPO/bench/fixtures/compile_free_metaclass_named" main.iyi
}
# A call on an abstract type no concrete class descends from is no error, and what reads it stays untyped.
abstract_leaf_port() {
  prelude_port abstract_leaf "$REPO/bench/fixtures/compile_abstract_leaf" main.iyi
}
# A `new` generated from an initialize a class inherits reads its restrictions in the class's own scope.
inherited_new_scope_port() {
  prelude_port inherited_new_scope "$REPO/bench/fixtures/compile_inherited_new_scope" main.iyi
}
inherited_new_program_port() {
  prelude_port inherited_new_program "$REPO/bench/fixtures/compile_inherited_new_scope" open.iyi
}
# Overloads compared through an alias read the traits an impl gave a type as parents at the impl's arguments.
# A lib names its types with aliases and typedefs: an alias is the type it names in a fun's types, and a typedef'd pointer's methods are the pointer's.
lib_alias_port() {
  prelude_port lib_alias "$REPO/bench/fixtures/compile_lib_alias" main.iyi
}
# The arguments past a lib fun's declared ones go to C widened (a float to a double, a small integer to an `int`), at both tiers.
lib_varargs_port() {
  prelude_port lib_varargs "$REPO/bench/fixtures/compile_lib_varargs" main.iyi \
    && prelude_port lib_varargs "$REPO/bench/fixtures/compile_lib_varargs" main.iyi --release
}
# A Float32 literal is the single nearest its decimal, rounded once.
float32_literal_port() {
  prelude_port float32_literal "$REPO/bench/fixtures/compile_float32_literal" main.iyi
}
# A splatted type parameter of a generic class or module is the tuple of the arguments it takes.
class_splat_port() {
  prelude_port class_splat "$REPO/bench/fixtures/compile_class_splat" main.iyi
}
# A number written through a pointer, or used as its offset, count or address, at the width the pointer needs, at both tiers.
pointer_numbers_port() {
  prelude_port pointer_numbers "$REPO/bench/fixtures/compile_pointer_numbers" main.iyi \
    && prelude_port pointer_numbers "$REPO/bench/fixtures/compile_pointer_numbers" main.iyi --release
}
# `T.class` and `T.type_vars` of the type a def's free variable names.
macro_type_class_port() {
  prelude_port macro_type_class "$REPO/bench/fixtures/compile_macro_type_class" main.iyi
}
# The methods of a node in macro code (macros/collections.iyi, strings.iyi, nodes.iyi), each fixture's output against hosted's.
macro_collections_port() {
  prelude_port macro_collections "$REPO/bench/fixtures/compile_macro_collections" main.iyi
}
# A literal a macro writes with escapes in it, integer literals in other bases, a hinted variable's name.
written_literals_port() {
  prelude_port written_literals "$REPO/bench/fixtures/compile_written_literals" main.iyi
}
# `==` and `hash` of the numbers whose arithmetic is std/int's and std/float's, without either and with both.
number_equality_shipped() {
  # A key that is not found ends the program.
  prelude_shipped number_equality "$REPO/bench/fixtures/compile_number_equality" $1.iyi || { [ -e "$WORK/cr_number_equality$EXE" ] && return 1; return 2; }
  [ "$(tr -d '\r' < "$WORK/out_cr_number_equality.txt" | tr '\n' ' ')" = "$NUMBER_EQUALITY" ]
}
number_equality_port() {
  local entry
  for entry in main imported; do
    prelude_port number_equality "$REPO/bench/fixtures/compile_number_equality" $entry.iyi \
      && prelude_port number_equality "$REPO/bench/fixtures/compile_number_equality" $entry.iyi --release || return 1
  done
}
# Two numbers of types that no loaded method compares are refused, and the module that has it is named.
NUMBER_PAIRS_DIR="$REPO/bench/fixtures/compile_number_pairs"
NUMBER_PAIRS_REFUSED="literal:UInt32:Int32:int case:Int32:Int16:int union:Int32:UInt32:int single:Float32:Float64:float wide_character:UInt16:Float64:int"
# number_pairs_refused shipped|port: 0 when every entry is refused with its sentence.
number_pairs_refused() {
  local row entry left right home
  for row in $NUMBER_PAIRS_REFUSED; do
    IFS=: read -r entry left right home <<< "$row"
    printf '%s\n' "\`==\` of $left and $right is in \`std/$home\`: \`import std/$home\`" > "$WORK/number_pair.txt"
    if [ "$1" = shipped ]; then
      refusal_shipped number_pair "$NUMBER_PAIRS_DIR" $entry.iyi prelude || return 1
      cmp -s "$WORK/msg_cr_number_pair.txt" "$WORK/number_pair.txt" || { set_why "$entry: $(cat "$WORK/msg_cr_number_pair.txt")"; return 1; }
    else
      cp "$WORK/number_pair.txt" "$WORK/msg_cr_number_pair.txt"
      refusal_port number_pair "$NUMBER_PAIRS_DIR" $entry.iyi prelude || return 1
    fi
  done
}
number_pairs_kept() {
  prelude_shipped number_pairs "$NUMBER_PAIRS_DIR" main.iyi && return 0
  set_why "$(grep -m1 '^Error' "$WORK/cr_number_pairs.log")"
  return 1
}
number_pairs_port() {
  prelude_port number_pairs "$NUMBER_PAIRS_DIR" main.iyi && prelude_port number_pairs "$NUMBER_PAIRS_DIR" main.iyi --release && number_pairs_refused port
}
# C structs and unions by value: to and from a program's own `fun`, through procs, and to the C library.
c_struct_values_port() {
  prelude_port c_struct_values "$REPO/bench/fixtures/compile_c_struct_values" main.iyi \
    && prelude_port c_struct_values "$REPO/bench/fixtures/compile_c_struct_values" main.iyi --release
}
c_struct_libc_port() {
  prelude_port c_struct_libc "$REPO/bench/fixtures/compile_c_struct_libc" main.iyi \
    && prelude_port c_struct_libc "$REPO/bench/fixtures/compile_c_struct_libc" main.iyi --release
}
# The atomic operations on a float, which hosted does not build.
atomic_float_port() {
  printf '1.5\n3.75\n3.75\n3.0\n3.0\n8.5\n8.5\ntrue\n1.0\n1.0\nfalse\n1.0\ntrue\ntrue\ntrue\ntrue\nfalse\n' > "$WORK/out_cr_atomic_float.txt"
  prelude_port atomic_float "$REPO/bench/fixtures/compile_atomic_float" main.iyi \
    && prelude_port atomic_float "$REPO/bench/fixtures/compile_atomic_float" main.iyi --release
}
# T.as_written (SPEC.md II.11): a library's macro writes what a program's types wrote. The hosted compiler has no such
# method, so what the program prints, and each refusal's words (refused.txt, a name and a sentence a line), are written down.
AW_DIR="$REPO/bench/fixtures/compile_as_written"
as_written_refusals() {
  local name said
  while IFS=$'\t' read -r name said <&3; do
    printf '%s\n' "$said" > "$WORK/msg_cr_as_written_$name.txt"
    refusal_port "as_written_$name" "$AW_DIR" "refused_$name.iyi" prelude || return 1
  done 3< <(tr -d '\r' < "$AW_DIR/refused.txt")
}
as_written_port() {
  tr -d '\r' < "$AW_DIR/expected.txt" > "$WORK/out_cr_as_written.txt"
  prelude_port as_written "$AW_DIR" main.iyi \
    && prelude_port as_written "$AW_DIR" main.iyi --release \
    && as_written_refusals
}
# A proc given to C or taken from it is a function pointer, a `fun`'s argument a def's.
c_procs_port() {
  prelude_port c_procs "$REPO/bench/fixtures/compile_c_procs" main.iyi \
    && prelude_port c_procs "$REPO/bench/fixtures/compile_c_procs" main.iyi --release
}
# A pointer to a method of a value holds the value as it was.
proc_pointers_port() {
  prelude_port proc_pointers "$REPO/bench/fixtures/compile_proc_pointers" main.iyi
}
# `out` of an instance variable, and of `_`.
lib_out_port() {
  prelude_port lib_out "$REPO/bench/fixtures/compile_lib_out" main.iyi
}
macro_strings_port() {
  printf '5000000000\nInt64\nInt32\n' > "$WORK/out_cr_macro_wide.txt"
  prelude_port macro_strings "$REPO/bench/fixtures/compile_macro_strings" main.iyi \
    && prelude_port macro_wide "$REPO/bench/fixtures/compile_macro_strings" wide.iyi
}
# Packed C structs, and one that includes another.
c_layouts_port() {
  prelude_port c_layouts "$REPO/bench/fixtures/compile_c_layouts" main.iyi \
    && prelude_port c_layouts "$REPO/bench/fixtures/compile_c_layouts" main.iyi --release
}
macro_node_fields_port() {
  prelude_port macro_node_fields "$REPO/bench/fixtures/compile_macro_node_fields" main.iyi
}
# A union stored into one of another alignment, a union's instance variable, the size of a module or an abstract struct.
union_storage_port() {
  prelude_port union_storage "$REPO/bench/fixtures/compile_union_storage" main.iyi \
    && prelude_port union_storage "$REPO/bench/fixtures/compile_union_storage" main.iyi --release
}
macro_numbers_port() {
  prelude_port macro_numbers "$REPO/bench/fixtures/compile_macro_numbers" main.iyi
}
top_self_port() {
  prelude_port top_self "$REPO/bench/fixtures/compile_top_self" main.iyi
}
import_in_body_port() {
  prelude_port import_in_body "$REPO/bench/fixtures/compile_import_in_body" main.iyi
}
# The address of a constant and of another object's variable, a value that never comes, an uninitialized class variable.
storage_places_port() {
  prelude_port storage_places "$REPO/bench/fixtures/compile_storage_places" main.iyi \
    && prelude_port storage_places "$REPO/bench/fixtures/compile_storage_places" main.iyi --release
}
settled_returns_port() {
  prelude_port settled_returns "$REPO/bench/fixtures/compile_settled_returns" main.iyi
}
# A block's parameter types are the virtual types of the classes the proc type written for it names.
block_input_virtual_port() {
  prelude_port block_input_virtual "$REPO/bench/fixtures/compile_block_input_virtual" main.iyi
}
# A union written in a return type of a def with free variables holds the virtual type of each class.
free_union_virtual_port() {
  prelude_port free_union_virtual "$REPO/bench/fixtures/compile_free_union_virtual" main.iyi
}
# What the typing rules of main_visitor.cr, call.cr, restrictions.cr and type_guess_visitor.cr say of ordinary programs, each
# fixture a page of them: constants with a written type, restrictions met part by part, procs whose result is dropped, the
# overloads a literal or an argument chooses, the block parameters an alias or a splat types, a variable a proc widens, numbers as
# type arguments, arrows among a restriction's alternatives, a lib that takes a prelude function's place, overloads by an alias,
# the parent's overload a `super` runs, the names a required file imports, casts where some of an argument's types are met,
# what an `if` leaves of a variable that only a branch that ends there gives a value, blocks and hashes of a variable a test
# leaves no type, a number a trait takes, what a macro reads of a union, the procs of a def nobody calls, what `@def` names in
# a proc, the type parameters a local variable and a proc write, what a task's block names without reading it, a captured
# local in a branch whose test leaves it no type, the metaclass of a union as a restriction, overloads
# that write an alias of a proc type or a free variable in a union, what a loop inside a loop
# starts with, a value held as a module where a generic is written, a tuple read by a range in a literal or a constant, what each
# of a def's yields and the exits of its block are typed by the others, the types a proc's assignments leave a local once all of
# them are known, a number that meets the type parameter an argument before it bound, and restrictions few programs write
# (a union written as a generic, an alias of a generic or of itself, a generic module's instance, a lib's typedef); the value
# of a branch beside one that is a loop, what is read straight off a dispatched call or a value narrowed to a
# generic class, the locals of initializers, the room a module's values take, a large value of an abstract struct given
# to a union, and a proc of the program that calls a def of a module it extends; what is asked of a jump that typing gives
# a type.
TYPING_FIXTURES="late_metaclass dead_capture generic_includer_subclasses generic_module_includer_subclasses abstract_generic_includer compared_instance_order silent_rows macro_listings macro_written_merge macro_alias_union generic_variance generic_module_walk generic_extend handler_narrowed_out condition_locals closured_passes class_self_procs abstract_answers widened_output imports_apart restriction_imports declared_passes initializer_scope abstract_class_value typed_const written_restrictions proc_results literal_overloads block_notation widened_fields number_arguments arrow_restrictions lib_over_prelude alias_order super_order required_imports partial_casts alias_procs narrowed_values trait_union_numbers union_relatives macro_generic_hierarchy uncalled_procs proc_def written_parameters task_names closured_dead union_metaclass_restriction alias_overloads unmade_instances alias_redefinitions loop_entries unset_branches module_generics tuple_ranges yield_answers kept_block_locals captured_values bound_literals rare_restrictions loop_branches settled_breaks dispatched_tuples initializer_locals typedef_self previous_arguments cleanup_entries dispatched_results generic_narrowing wide_virtual inherited_includes module_instances module_layouts extended_program nil_answer emptied_values names_after_a_loop block_own_locals block_unset_locals writes_made_again slot_of_passes closure_first_in_dead_code cleanup_names closure_macro_names splat_restriction splat_union_names alias_metaclass_again dead_jump dead_flow_reads unmade_generic valueless_calls proc_block_output macro_union_instances splat_dispatch alias_argument_again arrow_parts macro_union_merged macro_body_defer macro_resolved_union"
# What the front end makes of a program's text: the shapes a task group's answer is counted from, what a macro is given, which
# macro a name calls, and the forms the normalizer rewrites where only a parameter's default or a type holds them.
FRONT_FIXTURES="group_shapes macro_arguments macro_lookup default_values written_forms"
typing_port() {
  prelude_port "$1" "$REPO/bench/fixtures/compile_$1" main.iyi
}
# `-> Nil` takes no proc of another result, by the shipped compiler's words (compile_proc_block_output).
proc_output_refused_port() {
  refusal_port proc_output_refused "$REPO/bench/fixtures/compile_proc_block_output" refused.iyi prelude
}
# Unions of a generic's instances the port cannot tell are refused, never answered: instances below a class, which the
# shipped compiler merges into it, and a generic with a class below it (compile_macro_union_instances).
macro_union_instances_refused() {
  local file rc
  for file in merged subclassed subclassed_def; do
    rc=0
    rm -f "$WORK/iyi_union_$file$EXE"
    (cd "$REPO/bench/fixtures/compile_macro_union_instances" && "$COMPILE" "$file.iyi" -o "$WORK_NATIVE/iyi_union_$file$EXE" --target "$PORT_TARGET" --prelude) > "$WORK/iyi_union_$file.log" 2>&1 || rc=$?
    [ "$rc" -eq 1 ] && [ ! -e "$WORK/iyi_union_$file$EXE" ] && grep -qF -- 'alone is not ported to macros' "$WORK/iyi_union_$file.log" && continue
    printf '%s\n' "$file.iyi is not refused (rc=$rc): $(port_message "$WORK/iyi_union_$file.log")" > "$WORK/why"
    return 1
  done
  rc=0
  rm -f "$WORK/iyi_union_unmade$EXE"
  (cd "$REPO/bench/fixtures/compile_macro_union_instances" && "$COMPILE" unmade.iyi -o "$WORK_NATIVE/iyi_union_unmade$EXE" --target "$PORT_TARGET" --prelude) > "$WORK/iyi_union_unmade.log" 2>&1 || rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$WORK/iyi_union_unmade$EXE" ] && grep -qF -- "'TypeNode#class?' is not ported" "$WORK/iyi_union_unmade.log" && return 0
  printf '%s\n' "unmade.iyi is not refused (rc=$rc): $(port_message "$WORK/iyi_union_unmade.log")" > "$WORK/why"
  return 1
}
# A list hosted answers with an instance of a generic the port has not made is refused, never given short
# (compile_macro_listings): macro_listing_refused FILE WORDS.
macro_listing_refused() {
  local file=$1 words=$2 rc=0
  rm -f "$WORK/iyi_listing_$file$EXE"
  (cd "$REPO/bench/fixtures/compile_macro_listings" && "$COMPILE" "$file.iyi" -o "$WORK_NATIVE/iyi_listing_$file$EXE" --target "$PORT_TARGET" --prelude) > "$WORK/iyi_listing_$file.log" 2>&1 || rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$WORK/iyi_listing_$file$EXE" ] && grep -qF -- "$words" "$WORK/iyi_listing_$file.log" && return 0
  printf '%s\n' "$file is not refused with '$words' (rc=$rc): $(port_message "$WORK/iyi_listing_$file.log")" > "$WORK/why"
  return 1
}
macro_listing_refusals_port() {
  macro_listing_refused below '`subclasses` of Base has no answer here' \
    && macro_listing_refused chain '`all_subclasses` of Base has no answer here' \
    && macro_listing_refused resolved '`subclasses` of Base has no answer here' \
    && macro_listing_refused alias '`subclasses` of Base has no answer here' \
    && macro_listing_refused superclass '`subclasses` of G(Int32) has no answer here' \
    && macro_listing_refused class_object '`subclasses` of Base.class has no answer here' \
    && macro_listing_refused class_above "'TypeNode#superclass' is not ported" \
    && macro_listing_refused class_ancestors "'TypeNode#ancestors' is not ported" \
    && macro_listing_refused compared '`subclasses` of Base has no answer here' \
    && macro_listing_refused merged_instance 'which types `(First | Second)` merges into is not known'
}
# A block's result meets a written `C(Int32)` by hosted's walk too (compile_generic_module_walk).
GMW_DIR="$REPO/bench/fixtures/compile_generic_module_walk"
generic_module_walk_refusals_port() {
  local file
  for file in yielded unread handed; do
    refusal_shipped "walk_$file" "$GMW_DIR" "$file.iyi" prelude && refusal_port "walk_$file" "$GMW_DIR" "$file.iyi" prelude || return 1
  done
}
AO_DIR="$REPO/bench/fixtures/compile_argument_order"
# answers_as TAG EXPECTED WHO: the output of a program just run ($WORK/out_TAG.txt) is EXPECTED's, line by line.
answers_as() {
  tr -d '\r' < "$WORK/out_$1.txt" | cmp -s - "$2" && return 0
  printf '%s\n' "$1, $3: $(tr -d '\r' < "$WORK/out_$1.txt" | diff - "$2" | grep '^[<>]' | head -n 6 | tr '\n' ' ')" > "$WORK/why"
  return 1
}
# Which writes the shipped compiler loses (H86) is its code generator's choice of what to read again after the wait: the seven of
# hosted-receiver.txt on Linux, and on macOS and Windows the block's and the C struct's as well.
argument_order_shipped() {
  local receiver="$AO_DIR/hosted-receiver.txt"
  if [ "$HOST_ID" != linux-x86_64 ]; then
    sed -e 's/^a block: 42$/a block: 100/' -e 's/^a C struct: 41$/a C struct: 100/' "$receiver" > "$WORK/hosted-receiver.txt" || return 1
    receiver="$WORK/hosted-receiver.txt"
  fi
  prelude_shipped argument_order "$AO_DIR" main.iyi && answers_as cr_argument_order "$AO_DIR/hosted.txt" "the shipped compiler answers otherwise than hosted.txt" \
    && prelude_shipped argument_receiver "$AO_DIR" receiver.iyi && answers_as cr_argument_receiver "$receiver" "the shipped compiler answers otherwise than hosted-receiver.txt"
}
# argument_order_tier TAG ENTRY EXPECTED [--release]
argument_order_tier() {
  local rc=0
  rm -f "$WORK/iyi_$1$EXE"
  (cd "$AO_DIR" && "$COMPILE" "$2" -o "$WORK_NATIVE/iyi_$1$EXE" --target "$PORT_TARGET" --prelude ${4:-}) > "$WORK/iyi_$1.log" 2>&1 || {
    printf '%s\n' "$2 is refused: $(port_message "$WORK/iyi_$1.log")" > "$WORK/why"
    return 1
  }
  "$WORK/iyi_$1$EXE" > "$WORK/out_iyi_$1.txt" 2> /dev/null || rc=$?
  answers_as "iyi_$1" "$3" "${4:-the default tier} (rc=$rc)" && [ "$rc" -eq 0 ]
}
argument_order_port() {
  local tier
  printf '307\n' > "$WORK/argument_type.txt"
  printf '1008\n1008\n' > "$WORK/argument_pointer.txt"
  for tier in "" --release; do
    argument_order_tier argument_order main.iyi "$AO_DIR/expected.txt" $tier \
      && argument_order_tier argument_type another_type.iyi "$WORK/argument_type.txt" $tier \
      && argument_order_tier argument_pointer pointer.iyi "$WORK/argument_pointer.txt" $tier || return 1
  done
}
argument_receiver_port() {
  argument_order_tier argument_receiver receiver.iyi "$AO_DIR/expected-receiver.txt" \
    && argument_order_tier argument_receiver receiver.iyi "$AO_DIR/expected-receiver.txt" --release
}
# The defs of quiet.iyi whose arguments no later one changes: none has a copy.
argument_copies_port() {
  local copies
  (cd "$AO_DIR" && "$COMPILE" quiet.iyi -o "$WORK_NATIVE/argument_copies.ir" --target "$PORT_TARGET" --prelude --emit ir -O0) > "$WORK/argument_copies.log" 2>&1 || {
    printf '%s\n' "quiet.iyi is refused: $(port_message "$WORK/argument_copies.log")" > "$WORK/why"
    return 1
  }
  # An MSVC target's names have .2A. for `*`, .3A. for `:` and .3C. for `<`.
  copies=$(awk '/^define /{ name = $0; sub(/^[^@]*@/, "", name); here = name ~ /^[^<]*([*#:]|\.2A\.|\.23\.|\.3A\.)(a_variable|a_class_variable|an_answer)(<|\.3C\.)/; if (here) defs++ }
                here && /memcpy/ { found[name]++ } END { print defs + 0; for (n in found) print found[n] " in " n }' "$WORK/argument_copies.ir")
  [ "$copies" = 3 ] && return 0
  printf '%s\n' "copies in quiet.iyi's three defs: $(echo "$copies" | tr '\n' ' ')" > "$WORK/why"
  return 1
}
alias_overload_trait_parent_port() {
  prelude_port alias_overload_trait_parent "$REPO/bench/fixtures/compile_alias_overload_trait_parent" main.iyi
}
# A free variable only a nil argument's union restriction writes stays unbound, and no lookup of it is made.
free_nil_default_port() {
  prelude_port free_nil_default "$REPO/bench/fixtures/compile_free_nil_default" main.iyi \
    && refusal_port free_metaclass "$REPO/bench/fixtures/compile_free_nil_default" metaclass_refused.iyi prelude
}
# The entry is parsed before the prelude: beside a prelude that does not parse either, its own syntax error is told.
entry_first_port() {
  local rc=0 told
  (cd "$REPO/bench/fixtures/compile_entry_first" && IYI_PATH="$WORK_NATIVE/broken_prelude" "$COMPILE" main_refused.iyi -o "$WORK_NATIVE/iyi_entry_first$EXE" --target "$PORT_TARGET" --prelude) \
    > "$WORK/iyi_entry_first.log" 2>&1 || rc=$?
  told=$(port_message "$WORK/iyi_entry_first.log")
  [ "$rc" -eq 1 ] && [ "$told" = "Syntax error in main_refused.iyi:3:1: $(cat "$WORK/msg_cr_entry_first.txt")" ] && return 0
  echo "a syntax error in the entry beside one in the prelude (rc=$rc): $told" > "$WORK/why"
  return 1
}
# A variable guessed from what a parameter's method answers: the answer's type is looked up with the imports of the class's file.
guess_imports_port() {
  prelude_port guess_imports "$REPO/bench/fixtures/compile_guess_imports" main.iyi
}
# A block handed to a lock that writes a class type (`Driver.class`) is walked as hosted's cleanup walks it: its Share boundary is settled.
share_metaclass_port() {
  prelude_port share_metaclass "$REPO/bench/fixtures/compile_share_metaclass" main.iyi
}
# A macro writes an entry of a hash or named tuple literal it holds, `[]=`.
macro_hash_assign_port() {
  prelude_port macro_hash_assign "$REPO/bench/fixtures/compile_macro_hash_assign" main.iyi
}
macro_resolve_type_port() {
  prelude_port macro_resolve_type "$REPO/bench/fixtures/compile_macro_resolve_type" main.iyi
}
generic_metaclass_restriction_port() {
  prelude_port generic_metaclass_restriction "$REPO/bench/fixtures/compile_generic_metaclass_restriction" main.iyi
}
macro_var_exps_port() {
  prelude_port macro_var_exps "$REPO/bench/fixtures/compile_macro_var_exps" main.iyi
}
# `T.class` of a union a macro reads is the union's metaclass.
union_class_macro_port() {
  prelude_port union_class_macro "$REPO/bench/fixtures/compile_union_class_macro" main.iyi
}
# An argument that holds a leaf call below it, and a forwarded block that is one, leave the call that takes them untyped.
leaf_arguments_port() {
  prelude_port leaf_arguments "$REPO/bench/fixtures/compile_leaf_arguments" main.iyi
}
# Overloads that differ in the names a call must write, a splatted call of a proc, procs that differ in a result nobody reads.
named_overloads_port() {
  prelude_port named_overloads "$REPO/bench/fixtures/compile_named_overloads" main.iyi
}
generic_class_union_port() {
  local dir="$REPO/bench/fixtures/compile_generic_class_union"
  prelude_port generic_class_union "$dir" main.iyi && refusal_shipped generic_class_told "$dir" refused.iyi prelude &&
    refusal_port generic_class_told "$dir" refused.iyi prelude
}
# A class variable written `[] of Alias` or `{} of K => Alias` is typed by the aliases' types.
classvar_alias_literal_port() {
  prelude_port classvar_alias_literal "$REPO/bench/fixtures/compile_classvar_alias_literal" main.iyi
}
# A name only the file that wrote an inherited initialize imports reaches past a type of the class's own unit that file never imported.
inherited_new_shadow_port() {
  prelude_port inherited_new_shadow "$REPO/bench/fixtures/compile_inherited_new_shadow" main.iyi
}
# A recursive alias beside an overload of another type is compared through its target.
recursive_alias_overload_port() {
  prelude_port recursive_alias_overload "$REPO/bench/fixtures/compile_recursive_alias_overload" main.iyi
}
# Overloads placed again once the aliases resolve read each restriction with the imports of the file that wrote it.
overload_imports_port() {
  prelude_port overload_imports "$REPO/bench/fixtures/compile_overload_imports" main.iyi
}
# A recursive alias holding an alias its file imported (`Bytes`), met as the argument type of `Array#==`, is read with that file's imports.
alias_file_imports_port() {
  prelude_port alias_file_imports "$REPO/bench/fixtures/compile_alias_file_imports" main.iyi
}
# A receiverless call on a virtual self that one subclass answers is that subclass's def with it as self.
virtual_self_single_port() {
  prelude_port virtual_self_single "$REPO/bench/fixtures/compile_virtual_self_single" main.iyi
}
# `T[name]` of a named tuple type a macro reads is that entry's type.
macro_named_tuple_index_port() {
  prelude_port macro_named_tuple_index "$REPO/bench/fixtures/compile_macro_named_tuple_index" main.iyi
}
# Annotations of a def, a parameter and an instance variable come by annotation type.
macro_annotation_kinds_port() {
  prelude_port macro_annotation_kinds "$REPO/bench/fixtures/compile_macro_annotation_kinds" main.iyi
}
# A macro reads a `*T` generic's arguments as one Tuple in a method, and a generic struct's pointers from its variables.
macro_generic_queries_port() {
  prelude_port macro_generic_queries "$REPO/bench/fixtures/compile_macro_generic_queries" main.iyi
}
# The metaclass of a union, written in a restriction or looked up through a bound free variable.
union_metaclass_port() {
  prelude_port union_metaclass "$REPO/bench/fixtures/compile_union_metaclass" main.iyi
}
# A def declared to answer an error type has it as a virtual type.
error_contract_virtual_port() {
  prelude_port error_contract_virtual "$REPO/bench/fixtures/compile_error_contract_virtual" main.iyi
}
# A module of the program's own package by the name it had before its package's build named it still resolves, with hosted's warning.
moved_package_port() {
  prelude_port moved_package "$REPO/bench/fixtures/compile_moved_package" main.iyi || return 1
  local shipped port
  shipped=$(grep -E '^(In |Warning: )' "$WORK/cr_moved_package.log")
  port=$(grep -E '^(In |Warning: )' "$WORK/iyi_moved_package.log")
  [ -n "$shipped" ] && [ "$shipped" = "$port" ] && return 0
  printf '%s\n' "moved_package warned $port, the shipped build $shipped" > "$WORK/why"
  return 1
}

# compile_mod_packages: an `iyi.mod` makes the requirements' modules importable (SPEC.md III.7): by path, by the short name
# the line gives (`as a`), a major version and a package's own short names; a replaced module builds from its directory; a
# package reads its own files and the standard library and nothing of the program's; MVS takes the highest minimum, and the
# first build writes the `iyi.sum` a second one holds the checkouts to. The checkouts are in the module cache already
# (IYI_CACHE_DIR), so no network or git is involved here; compile_mod_fetch below clones them.
MP_FIX="$REPO/bench/fixtures/compile_mod_packages"
MP_H="$WORK/mp_h"
MP_P="$WORK/mp_p"
# mod_seed DIR: a copy of the fixture with the checkouts of liba and libb in DIR's module cache.
mod_seed() {
  rm -rf "$1"
  mkdir -p "$1/cache/mod/example.test/user" "$1/proj"
  cp -R "$MP_FIX/app" "$MP_FIX/libc" "$1/proj/"
  cp -R "$MP_FIX/liba_v1.0.0" "$1/cache/mod/example.test/user/liba@v1.0.0"
  cp -R "$MP_FIX/liba_v1.1.0" "$1/cache/mod/example.test/user/liba@v1.1.0"
  cp -R "$MP_FIX/libb" "$1/cache/mod/example.test/user/libb@v1.0.0"
}
# mod_shipped TAG DIR ENTRY: the shipped compiler builds ENTRY of DIR/proj/app against DIR's cache; it runs.
mod_shipped() {
  local tag=$1 dir=$2 entry=$3 rc=0
  rm -f "$dir/out_cr$EXE"
  (cd "$dir/proj/app" && IYI_CACHE_DIR="$(native_path "$dir")/cache" "$IYI" build -o "$(native_path "$dir")/out_cr$EXE" "$entry") > "$WORK/cr_$tag.log" 2>&1 || return 1
  "$dir/out_cr$EXE" > "$WORK/out_cr_$tag.txt" 2> /dev/null
}
# mod_port TAG DIR ENTRY: the pure compiler builds it; it prints what the shipped build printed, and iyi.sum is the same file.
mod_port() {
  local tag=$1 dir=$2 entry=$3 run_rc=0
  rm -f "$dir/out_iyi$EXE"
  (cd "$dir/proj/app" && IYI_CACHE_DIR="$(native_path "$dir")/cache" "$COMPILE" "$entry" -o "$(native_path "$dir")/out_iyi$EXE" --target "$PORT_TARGET" --prelude) > "$WORK/iyi_$tag.log" 2>&1 || {
    printf '%s\n' "$tag is refused: $(port_message "$WORK/iyi_$tag.log")" > "$WORK/why"
    return 1
  }
  "$dir/out_iyi$EXE" > "$WORK/out_iyi_$tag.txt" 2> /dev/null || run_rc=$?
  if [ "$run_rc" -ne 0 ] || ! cmp -s "$WORK/out_iyi_$tag.txt" "$WORK/out_cr_$tag.txt"; then
    printf '%s\n' "$tag printed $(tr '\n' '|' < "$WORK/out_iyi_$tag.txt") (rc=$run_rc), the shipped build $(tr '\n' '|' < "$WORK/out_cr_$tag.txt")" > "$WORK/why"
    return 1
  fi
  return 0
}
# mod_pair TAG ENTRY: both compilers, each in its own seeded copy with no iyi.sum; the sums they write are the same file, and
# a second build of each holds the checkouts to it.
mod_pair_shipped() {
  mod_seed "$MP_H" && mod_shipped "$1" "$MP_H" "$2"
}
mod_pair_port() {
  mod_seed "$MP_P" && mod_port "$1" "$MP_P" "$2" || return 1
  if ! cmp -s "$MP_H/proj/app/iyi.sum" "$MP_P/proj/app/iyi.sum"; then
    printf '%s\n' "$1 wrote another iyi.sum: $(tr '\n' '|' < "$MP_P/proj/app/iyi.sum") (the shipped compiler: $(tr '\n' '|' < "$MP_H/proj/app/iyi.sum"))" > "$WORK/why"
    return 1
  fi
  # The second build reads the sum it wrote and builds the same program.
  mod_port "$1" "$MP_P" "$2"
}
# mod_refusal TAG EDIT...: both compilers refuse the fixture as edited by the shell commands EDIT (run in a seeded copy's
# proj directory), with the same first Error line.
# The two copies' directories read DIR, however the host spells a path (Windows writes \).
mod_refusal_text() {
  tr '\\' '/' | sed -E 's#[^ ]*/mp_[hp]/#DIR/#g; s#[^ ]*/mp_[hp]$#DIR#'
}
mod_refusal() {
  local tag=$1 edit=$2 entry=${3:-main.iyi} rc_h=0 rc_p=0 dir
  for dir in "$MP_H" "$MP_P"; do
    mod_seed "$dir"
    (cd "$dir/proj" && eval "$edit") > /dev/null 2>&1 || { printf '%s\n' "$tag: the edit failed" > "$WORK/why"; return 1; }
  done
  (cd "$MP_H/proj/app" && IYI_CACHE_DIR="$(native_path "$MP_H")/cache" "$IYI" build -o "$(native_path "$MP_H")/out_cr$EXE" "$entry") > "$WORK/cr_$tag.log" 2>&1 || rc_h=$?
  local expected got
  expected="$(hosted_message "$WORK/cr_$tag.log" | mod_refusal_text)"
  if [ "$rc_h" -eq 0 ] || [ -z "$expected" ]; then
    printf '%s\n' "$tag: the shipped compiler builds it (rc=$rc_h)" > "$WORK/why"
    return 1
  fi
  rm -f "$MP_P/out_iyi$EXE"
  (cd "$MP_P/proj/app" && IYI_CACHE_DIR="$(native_path "$MP_P")/cache" "$COMPILE" "$entry" -o "$(native_path "$MP_P")/out_iyi$EXE" --target "$PORT_TARGET" --prelude) > "$WORK/iyi_$tag.log" 2>&1 || rc_p=$?
  got="$(port_message "$WORK/iyi_$tag.log" | mod_refusal_text)"
  if [ "$rc_p" -ne 1 ] || [ -e "$MP_P/out_iyi$EXE" ] || [ "$got" != "$expected" ]; then
    printf '%s\n' "$tag is refused (rc=$rc_p) with: $got (the shipped compiler: $expected)" > "$WORK/why"
    return 1
  fi
  return 0
}
mod_refusals_port() {
  mod_refusal uncovered "printf 'import github.com/x/y\nputs 1\n' > app/refuse.iyi" refuse.iyi &&
  mod_refusal uncovered_inside "printf 'import example.test/user/libz/deep\nputs 1\n' > app/refuse.iyi" refuse.iyi &&
  mod_refusal no_module "printf 'import example.test/user/liba/nope\nputs 1\n' > app/refuse.iyi" refuse.iyi &&
  mod_refusal no_short_module "printf 'import a/nope\nputs 1\n' > app/refuse.iyi" refuse.iyi &&
  mod_refusal package_no_module "printf 'module ext\nimport missing\n' > libc/ext.iyi" &&
  mod_refusal short_and_directory "mkdir app/a && printf 'module a/x\npub def x : Int32\n  1\nend\n' > app/a/x.iyi && printf 'import a/x\nputs 1\n' > app/refuse.iyi" refuse.iyi &&
  mod_refusal tampered_sum "cp \"$MP_FIX/iyi.sum.pinned\" app/iyi.sum && sed -i.bak 's/liba v1.1.0 h2:9f69/liba v1.1.0 h2:0000/' app/iyi.sum && rm -f app/iyi.sum.bak" &&
  mod_refusal using_wall "printf 'import util\nimport a::{greeting}\nputs greeting\n' > app/wall.iyi" wall.iyi &&
  mod_refusal bad_directive "printf 'module example.test/user/app\nbogus x\n' > app/iyi.mod" &&
  mod_refusal bad_require "printf 'module example.test/user/app\nrequire example.test/user/liba\n' > app/iyi.mod" &&
  mod_refusal replace_missing "printf 'module example.test/user/app\nrequire example.test/user/libc v1.0.0\nreplace example.test/user/libc => ../nowhere\n' > app/iyi.mod" &&
  mod_refusal major_mismatch "printf 'module example.test/user/app\nrequire example.test/user/lib/v2 v1.0.0\n' > app/iyi.mod"
}
mod_packages_port() {
  mod_pair_port mod_packages main.iyi && mod_refusals_port
}

# compile_mod_fetch: a requirement not in the module cache is fetched - git, from IYI_MOD_MIRROR, the offline hook, at the tag
# `v<version>` - verified, written to iyi.sum and kept: the second build reads the cache and needs no mirror. What the pure
# compiler fetches hashes to what the shipped compiler's fetch does (the sums are the same file), and the build prints the same.
MM_ROOT="$WORK/mm"
mod_mirror_setup() {
  local name tag src
  rm -rf "$MM_ROOT"
  mkdir -p "$MM_ROOT/work" "$MM_ROOT/mirror/example.test/user"
  printf '[commit]\n\tgpgsign = false\n[tag]\n\tgpgsign = false\n[user]\n\tname = t\n\temail = t@t\n' > "$MM_ROOT/gitconfig"
  export GIT_CONFIG_GLOBAL="$(native_path "$MM_ROOT")/gitconfig" GIT_CONFIG_NOSYSTEM=1
  git init -q "$MM_ROOT/work/liba" && git init -q "$MM_ROOT/work/libb" || return 1
  for tag in 1.0.0 1.1.0; do
    find "$MM_ROOT/work/liba" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
    cp -R "$MP_FIX/liba_v$tag/." "$MM_ROOT/work/liba/"
    git -C "$MM_ROOT/work/liba" add -A && git -C "$MM_ROOT/work/liba" commit -qm "v$tag" && git -C "$MM_ROOT/work/liba" tag "v$tag" || return 1
  done
  cp -R "$MP_FIX/libb/." "$MM_ROOT/work/libb/"
  git -C "$MM_ROOT/work/libb" add -A && git -C "$MM_ROOT/work/libb" commit -qm v1.0.0 && git -C "$MM_ROOT/work/libb" tag v1.0.0 || return 1
  for name in liba libb; do
    git clone -q --bare "$MM_ROOT/work/$name" "$MM_ROOT/mirror/example.test/user/$name" || return 1
  done
}
# mod_fetch_build WHO DIR: DIR gets the project and an empty cache, and WHO ("shipped" or "port") builds main.iyi in it against the mirror.
mod_fetch_build() {
  local who=$1 dir=$2 rc=0
  rm -rf "$dir"
  mkdir -p "$dir/proj" "$dir/cache"
  cp -R "$MP_FIX/app" "$MP_FIX/libc" "$dir/proj/"
  mod_fetch_again "$who" "$dir" "$(native_path "$MM_ROOT")/mirror"
}
# mod_fetch_again WHO DIR MIRROR: build again in DIR (a mirror that is not there is no mirror).
mod_fetch_again() {
  local who=$1 dir=$2 mirror=$3 rc=0
  rm -f "$dir/out$EXE"
  if [ "$who" = shipped ]; then
    (cd "$dir/proj/app" && IYI_MOD_MIRROR="$mirror" IYI_CACHE_DIR="$(native_path "$dir")/cache" "$IYI" build -o "$(native_path "$dir")/out$EXE" main.iyi) > "$dir/build.log" 2>&1 || return 1
  else
    (cd "$dir/proj/app" && IYI_MOD_MIRROR="$mirror" IYI_CACHE_DIR="$(native_path "$dir")/cache" "$COMPILE" main.iyi -o "$(native_path "$dir")/out$EXE" --target "$PORT_TARGET" --prelude) > "$dir/build.log" 2>&1 || {
      printf '%s\n' "the pure compiler's fetch is refused: $(port_message "$dir/build.log")" > "$WORK/why"
      return 1
    }
  fi
  "$dir/out$EXE" > "$dir/out.txt" 2> /dev/null
}
mod_fetch_port() {
  mod_fetch_build port "$WORK/mm_p" || { [ -s "$WORK/why" ] || printf '%s\n' "the pure compiler's fetch did not build" > "$WORK/why"; return 1; }
  if ! cmp -s "$WORK/mm_h/out.txt" "$WORK/mm_p/out.txt"; then
    printf '%s\n' "the fetched program printed $(tr '\n' '|' < "$WORK/mm_p/out.txt"), the shipped compiler's $(tr '\n' '|' < "$WORK/mm_h/out.txt")" > "$WORK/why"
    return 1
  fi
  if ! cmp -s "$WORK/mm_h/proj/app/iyi.sum" "$WORK/mm_p/proj/app/iyi.sum"; then
    printf '%s\n' "the fetched tree sums differently: $(tr '\n' '|' < "$WORK/mm_p/proj/app/iyi.sum") (the shipped compiler: $(tr '\n' '|' < "$WORK/mm_h/proj/app/iyi.sum"))" > "$WORK/why"
    return 1
  fi
  # The checkouts are kept: with no mirror the second build is the cache's.
  mod_fetch_again port "$WORK/mm_p" "$(native_path "$WORK")/no-mirror" || { [ -s "$WORK/why" ] || printf '%s\n' "the second build did not read the cache" > "$WORK/why"; return 1; }
  cmp -s "$WORK/mm_h/out.txt" "$WORK/mm_p/out.txt"
}
# A global path (`::Base`) reads the names the files without a module header import; a file with a header reaches one of them
# only by importing it itself, and a macro's path meets no such wall.
global_path_port() {
  prelude_port global_main "$GP_DIR" main.iyi && prelude_port global_own "$GP_DIR" own_ok.iyi && prelude_port global_lone "$GP_DIR" lone.iyi \
    && prelude_port global_parents "$GP_DIR" parents.iyi && refusal_port global_wall "$GP_DIR" wall_refused.iyi prelude
}
# A module whose name ends like one it imports (`module b/shape` importing `shape`): a path through it reaches what its
# file imports, as from any module, and its own items come before them, at whatever depth the path is written.
module_names_port() {
  prelude_port names_path "$MN_DIR" main.iyi && refusal_port names_own "$MN_DIR" own_refused.iyi prelude \
    && refusal_port names_bare "$MN_DIR" bare_refused.iyi prelude
}
# A call with no receiver asks each scope around it in hosted's order: a unit's own defs, then what its file imports, then
# the module around it (the root module of a program with an iyi.mod, around every other), and defs that take only some of
# an argument's types leave it to the next. Two imports that take it are ambiguous, however many come between them.
scope_owned_port() {
  prelude_port scope_owned "$SO_DIR" main.iyi
}
root_names_port() {
  prelude_port root_names "$RN_DIR" main.iyi && refusal_port root_clash "$RN_DIR" clash_refused.iyi prelude \
    && refusal_port root_global "$RN_DIR" global_refused.iyi prelude && refusal_port root_cast "$RN_DIR" cast_refused.iyi prelude
}
# A type or a constant the module around a file imports answers before the root module's own, and only where the file
# reaches it.
outer_names_port() {
  prelude_port outer_names "$ON_DIR" main.iyi && refusal_port outer_wall "$ON_DIR" refused.iyi prelude
}
# The names a template writes are typed with the scope of the macro that renders it and meet no import wall of that
# macro's file.
template_names_port() {
  prelude_port template_names "$TN_DIR" main.iyi
}
# A name a module marks `pub` stays exported when a later declaration replaces the marked one: both import forms bring
# the declaration that stands, two modules that export it are ambiguous, and a reopened annotation is its module's own.
ER_DIR="$REPO/bench/fixtures/compile_export_redef"
export_redef_port() {
  prelude_port export_redef "$ER_DIR" main.iyi && refusal_port export_ambig "$ER_DIR" ambig.iyi prelude \
    && refusal_port export_annot "$ER_DIR" annot_refused.iyi prelude
}
finished_port() {
  init_rank_port finished_loaded "$FR_DIR" loaded.iyi && init_rank_port finished_late "$FR_DIR" loaded_late.iyi \
    && init_rank_port finished_dir "$FR_DIR" other_dir.iyi && init_rank_port finished_first "$FR_DIR" first_refused.iyi
}
if init_rank_shipped req_path "$RP_DIR" main.iyi "$RP_PATH" && init_rank_shipped req_dot "$RP_DIR" dot.iyi "$RP_DOT_PATH" \
   && [ "$(cat "$WORK/out_cr_req_path.txt")" = Q867abcdE ] && [ "$(cat "$WORK/out_cr_req_dot.txt")" = QTE ] \
   && req_path_port; then
  echo "  compile_require_path: identical stdout ($(cat "$WORK/out_cr_req_path.txt"), $(cat "$WORK/out_cr_req_dot.txt")) from names on IYI_PATH"
else
  echo "  FAIL: a require found on IYI_PATH diverged: $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_req_path.log" 2>/dev/null
  status=1
fi
rm -f "$WORK/why"
ER_TOLD='second made hidden first+again mac def macro hook'
if prelude_shipped export_redef "$ER_DIR" main.iyi && [ "$(tr -d '\r' < "$WORK/out_cr_export_redef.txt")" = "$(printf '%s\n%s' "$ER_TOLD" "$ER_TOLD")" ] \
   && refusal_shipped export_ambig "$ER_DIR" ambig.iyi prelude && refusal_shipped export_annot "$ER_DIR" annot_refused.iyi prelude \
   && export_redef_port; then
  echo "  compile_export_redef: a replaced \`pub\` declaration stays exported, and the same two refusals"
else
  echo "  FAIL: compile_export_redef: $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_export_redef.log" 2>/dev/null
  status=1
fi
rm -f "$WORK/why"
if init_rank_shipped names_ok "$HN_DIR" ok.iyi "$HN_PATH" && [ "$(cat "$WORK/out_cr_names_ok.txt")" = znyZE ] \
   && refusal_shipped names_wrong "$HN_DIR" wrong.iyi && refusal_shipped names_wrong_glob "$HN_DIR" wrong_glob.iyi \
   && refusal_shipped names_none "$HN_DIR" none.iyi && IYI_PATH="$HN_PATH" refusal_shipped names_other "$HN_DIR" other.iyi \
   && grep -q "declares .module pkg/z" "$WORK/msg_cr_names_wrong.txt" && grep -q "has no .module lib/n. header" "$WORK/msg_cr_names_none.txt" \
   && header_names_port; then
  echo "  compile_header_names: identical stdout ($(cat "$WORK/out_cr_names_ok.txt")), the same three refusals, and a fourth refused by both (the names of a type another file declares)"
else
  echo "  FAIL: the names of an import diverged: $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_names_ok.log" 2>/dev/null
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped private_ok "$PF_DIR" ok.iyi && [ "$(tr -d '\r' < "$WORK/out_cr_private_ok.txt")" = "$(printf '9\n2\n3')" ] \
   && prelude_shipped private_under "$PF_DIR" under_ok.iyi && [ "$(tr -d '\r' < "$WORK/out_cr_private_under.txt")" = 4 ] \
   && refusal_shipped private_class "$PF_DIR" class_refused.iyi prelude && refusal_shipped private_const "$PF_DIR" const_refused.iyi prelude \
   && refusal_shipped private_require "$PF_DIR" require_refused.iyi prelude \
   && prelude_shipped private_two "$PF_DIR" two_files.iyi && [ "$(wc -l < "$WORK/out_cr_private_two.txt")" -eq 12 ] \
   && refusal_shipped private_two_error "$PF_DIR" two_refused.iyi prelude \
   && [ "$(cat "$WORK/msg_cr_private_class.txt")" = "undefined constant OP" ] && [ "$(cat "$WORK/msg_cr_private_const.txt")" = "undefined constant OQ" ] \
   && private_file_port; then
  echo "  compile_private_file: identical stdout (own private name, a name declared under another file's) and the same three refusals (undefined constant OP, OQ, OP), and two files' types of one name are two types"
else
  echo "  FAIL: a private name of another file diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped enum_import "$EI_DIR" main.iyi && [ "$(tr -d '\r' < "$WORK/out_cr_enum_import.txt")" = "$(printf '66\n1\ntrue\nApp::Base::Base::Slot::Deep::Extra')" ] \
   && enum_import_port; then
  echo "  compile_enum_import: identical stdout ($(tr -d '\r' < "$WORK/out_cr_enum_import.txt" | tr '\n' ' '))"
else
  echo "  FAIL: an enum under an imported type diverged: $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_enum_import.log" 2>/dev/null
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped proc_alias "$REPO/bench/fixtures/compile_proc_alias" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_proc_alias.txt")" = "$(printf '2\nProc(Int32, Int32)\n3\nProc(Item, Int32)\n5\nProc((Int32 | Int64), Int32)')" ] \
   && proc_alias_port; then
  echo "  compile_proc_alias: identical stdout ($(tr -d '\r' < "$WORK/out_cr_proc_alias.txt" | tr '\n' ' '))"
else
  echo "  FAIL: an alias in a proc literal's types diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped free_block_output "$REPO/bench/fixtures/compile_free_block_output" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_free_block_output.txt")" = "$(printf 'Int32\nBool\nNil\nInt32\nBool\nArray(Int32)\nInt32\nInt32\nBool\nInt32 (Bool | Int32)\nBool (Bool | Int32)\nInt32 (Bool | Int32)\nBool (Bool | Int32)\nNil (Bool | Int32)')" ] \
   && free_block_output_port; then
  echo "  compile_free_block_output: identical stdout ($(tr -d '\r' < "$WORK/out_cr_free_block_output.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a block output binding a free variable diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped alias_imports "$REPO/bench/fixtures/compile_alias_imports" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_alias_imports.txt")" = "$(printf 'Std::Time::Time\n1\nNil\nStd::Time::Time\n5\nStd::Time::Span\nAl::Box(Std::Time::Time)\n2020\nStd::Time::Time')" ] \
   && alias_imports_port; then
  echo "  compile_alias_imports: identical stdout ($(tr -d '\r' < "$WORK/out_cr_alias_imports.txt" | tr '\n' ' '))"
else
  echo "  FAIL: an imported alias diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped scope_fallthrough "$REPO/bench/fixtures/compile_scope_fallthrough" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_scope_fallthrough.txt")" = "$(printf '6\nab...\n* ab\n8\ntrue\n3\nown3\nquiet line 2\nLOUD LINE 2')" ] \
   && scope_fallthrough_port; then
  echo "  compile_scope_fallthrough: identical stdout ($(tr -d '\r' < "$WORK/out_cr_scope_fallthrough.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a receiverless call fell through to the imports differently: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped tuple_union_cast "$REPO/bench/fixtures/compile_tuple_union_cast" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_tuple_union_cast.txt")" = "$(printf '"--a" nil\nnil "--b"\n"x" "y"\nnone\nNamedTuple(b: String, a: Int32)\nnil\n{1, 2}\n{nil, 3}\n"text"')" ] \
   && tuple_union_cast_port; then
  echo "  compile_tuple_union_cast: identical stdout ($(tr -d '\r' < "$WORK/out_cr_tuple_union_cast.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a tuple assigned into a union diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped free_metaclass_named "$REPO/bench/fixtures/compile_free_metaclass_named" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_free_metaclass_named.txt")" = "$(printf '/a Nil 200\n/b Int32 200\n/c String 404\n/d Nil 201\n/e Array(Int32) 201\nFloat64\n/f nil Bool 2\n/g 2 Nil v1\nNil/p\nInt32/q\nString/r\nNil/s7\nBool/t7')" ] \
   && free_metaclass_named_port; then
  echo "  compile_free_metaclass_named: identical stdout ($(tr -d '\r' < "$WORK/out_cr_free_metaclass_named.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a free metaclass named argument diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped import_macro "$REPO/bench/fixtures/compile_import_macro" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_import_macro.txt")" = "$(printf '<top>\n<page>\n<a><b>\nouter(inner)\n[<both>]')" ] \
   && import_macro_port; then
  echo "  compile_import_macro: identical stdout ($(tr -d '\r' < "$WORK/out_cr_import_macro.txt" | tr '\n' ' '))"
else
  echo "  FAIL: an imported macro diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped struct_trait_union "$REPO/bench/fixtures/compile_struct_trait_union" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_struct_trait_union.txt")" = "$(printf 'error: cancelled\nerror: closed 3\nerror: closed 9\nerror: closed 1\ntext: five')" ] \
   && struct_trait_union_port; then
  echo "  compile_struct_trait_union: identical stdout ($(tr -d '\r' < "$WORK/out_cr_struct_trait_union.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a struct assigned into a union of its trait diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if [ "$HOST_OS" = windows ]; then
  host_limited "selfhost_compile: compile_lib_to_unsafe and compile_proc_to_c call strlen, atoi and qsort, which the native linker's import table does not list"
elif prelude_shipped lib_to_unsafe "$REPO/bench/fixtures/compile_lib_to_unsafe" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_lib_to_unsafe.txt")" = "$(printf '5\n0\n4096\n6\n12')" ] \
   && lib_to_unsafe_port; then
  echo "  compile_lib_to_unsafe: identical stdout ($(tr -d '\r' < "$WORK/out_cr_lib_to_unsafe.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a lib argument converted by to_unsafe diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped const_path_value "$REPO/bench/fixtures/compile_const_path_value" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_const_path_value.txt")" = "$(printf '_csrf_token\n_csrf_token\n[1, 2, 3]\n1.5\ntrue')" ] \
   && const_path_value_port; then
  echo "  compile_const_path_value: identical stdout ($(tr -d '\r' < "$WORK/out_cr_const_path_value.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a constant that is a path to a string constant diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped virtual_args "$REPO/bench/fixtures/compile_virtual_args" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_virtual_args.txt")" = "$(printf 'xBlank\nxBlank\nno\naOther\n\nBlank\nBlank')" ] \
   && virtual_args_port; then
  echo "  compile_virtual_args: identical stdout ($(tr -d '\r' < "$WORK/out_cr_virtual_args.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a class with subclasses written in a block's input or a generic's arguments diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped late_taken "$REPO/bench/fixtures/compile_late_taken" main.iyi && late_taken_port; then
  echo "  compile_late_taken: identical stdout ($(tr -d '\r' < "$WORK/out_cr_late_taken.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_late_taken diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped late_branch "$REPO/bench/fixtures/compile_late_branch" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_late_branch.txt")" = "$(printf 'nil\nSession\nnil\n4')" ] \
   && late_branch_port; then
  echo "  compile_late_branch: identical stdout ($(tr -d '\r' < "$WORK/out_cr_late_branch.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_late_branch diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped late_values "$REPO/bench/fixtures/compile_late_values" main.iyi && late_values_port; then
  echo "  compile_late_values: identical stdout ($(tr -d '\r' < "$WORK/out_cr_late_values.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_late_values diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped late_const "$REPO/bench/fixtures/compile_late_const" main.iyi && late_const_port; then
  echo "  compile_late_const: identical stdout ($(tr -d '\r' < "$WORK/out_cr_late_const.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_late_const diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped late_ring "$REPO/bench/fixtures/compile_late_ring" main.iyi && late_ring_port; then
  echo "  compile_late_ring: identical stdout ($(tr -d '\r' < "$WORK/out_cr_late_ring.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_late_ring diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped late_again "$REPO/bench/fixtures/compile_late_again" main.iyi && late_again_port; then
  echo "  compile_late_again: identical stdout ($(tr -d '\r' < "$WORK/out_cr_late_again.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_late_again diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped leaf_branch "$REPO/bench/fixtures/compile_leaf_branch" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_leaf_branch.txt")" = "$(printf 'nil')" ] \
   && leaf_branch_port; then
  echo "  compile_leaf_branch: identical stdout ($(tr -d '\r' < "$WORK/out_cr_leaf_branch.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_leaf_branch diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_program_wide "$REPO/bench/fixtures/compile_macro_program_wide" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_program_wide.txt")" = "$(printf 'in\nt\nt\nin other\nt')" ] \
   && macro_program_wide_port; then
  echo "  compile_macro_program_wide: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_program_wide.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_macro_program_wide diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped share_pointerof "$REPO/bench/fixtures/compile_share_pointerof" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_share_pointerof.txt")" = "$(printf '10\n22')" ] \
   && share_pointerof_port; then
  echo "  compile_share_pointerof: identical stdout ($(tr -d '\r' < "$WORK/out_cr_share_pointerof.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_share_pointerof diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped proc_indirect "$REPO/bench/fixtures/compile_proc_indirect" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_proc_indirect.txt")" = "$(printf '171\n271\n261\n2007\n29\n369\n9\n315')" ] \
   && proc_indirect_port; then
  echo "  compile_proc_indirect: identical stdout ($(tr -d '\r' < "$WORK/out_cr_proc_indirect.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_proc_indirect diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped file_variables "$REPO/bench/fixtures/compile_file_variables" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_file_variables.txt" | sed -n 4,6p)" = "$(printf 'one: numbers 2 6 7 one (Int32 | String) 2/2 1 texts ab kept-by-one-file "set" c (Char | Float64) 2.5\n6\n2 x')" ] \
   && file_variables_port; then
  echo "  compile_file_variables: identical stdout, default and --release"
else
  echo "  FAIL: compile_file_variables diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped leaf_paren "$REPO/bench/fixtures/compile_leaf_paren" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_leaf_paren.txt")" = "$(printf 'ok\nbelow')" ] \
   && leaf_paren_port; then
  echo "  compile_leaf_paren: identical stdout ($(tr -d '\r' < "$WORK/out_cr_leaf_paren.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_leaf_paren diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped c_struct_nested "$REPO/bench/fixtures/compile_c_struct_nested" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_c_struct_nested.txt")" = "$(printf '%s' "5 0 0 3 0 -3 65536|5 0 0 3 0 40 65536|5 0 0 3 0 -3 65536|made|1 77 0 0 9 0 0|200|5 0 0 3 8 -3 65536|5 0 0 3 8 -3 65536|55 0 0 3 0 40 65536" | tr '|' '\n')" ] \
   && c_struct_nested_port; then
  echo "  compile_c_struct_nested: identical stdout ($(tr -d '\r' < "$WORK/out_cr_c_struct_nested.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_c_struct_nested diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped proc_offsetof "$REPO/bench/fixtures/compile_proc_offsetof" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_proc_offsetof.txt")" = "$(printf '%s' "4|0 4" | tr '|' '\n')" ] \
   && proc_offsetof_port; then
  echo "  compile_proc_offsetof: identical stdout ($(tr -d '\r' < "$WORK/out_cr_proc_offsetof.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_proc_offsetof diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped generic_self_ref "$REPO/bench/fixtures/compile_generic_self_ref" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_generic_self_ref.txt")" = "$(printf 'b named (Node(String) | Nil) 0 Named(String)\n4 last (Node(Int32) | Nil) 0 Last\n3 (Node(Int32) | Nil) 1 Node(Int32)')" ] \
   && generic_self_ref_port; then
  echo "  compile_generic_self_ref: identical stdout ($(tr -d '\r' < "$WORK/out_cr_generic_self_ref.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_generic_self_ref diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped block_nil_value "$REPO/bench/fixtures/compile_block_nil_value" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_block_nil_value.txt")" = "$(printf '%s' "70|cell 9|nil|3|nil|cell 8" | tr '|' '\n')" ] \
   && block_nil_value_port; then
  echo "  compile_block_nil_value: identical stdout ($(tr -d '\r' < "$WORK/out_cr_block_nil_value.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_block_nil_value diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped class_var_base "$REPO/bench/fixtures/compile_class_var_base" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_class_var_base.txt")" = "$(printf '%s' "kid Kid kid Base|kid|base Base base Base|base|kid" | tr '|' '\n')" ] \
   && class_var_base_port; then
  echo "  compile_class_var_base: identical stdout ($(tr -d '\r' < "$WORK/out_cr_class_var_base.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_class_var_base diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
# Hosted cannot build the thread-local on Windows and macOS (the function that finds it takes an address of its caller's: "Module
# validation failed: Referring to an instruction in another function!"), so there the port is held to the lines alone.
CLASS_VAR_VIRTUAL="$(printf '%s' "8 2 11|8 2 11|8 2 11|9 3 21|9|8|8|100|100|100|100" | tr '|' '\n')"
class_var_virtual_shipped() {
  if [ "$HOST_OS" != linux ]; then
    printf '%s\n' "$CLASS_VAR_VIRTUAL" > "$WORK/out_cr_class_var_virtual.txt"
    host_limited "selfhost_compile: hosted does not build compile_class_var_virtual on Windows and macOS"
    return 0
  fi
  prelude_shipped class_var_virtual "$REPO/bench/fixtures/compile_class_var_virtual" main.iyi
}
if class_var_virtual_shipped \
   && [ "$(tr -d '\r' < "$WORK/out_cr_class_var_virtual.txt")" = "$CLASS_VAR_VIRTUAL" ] \
   && class_var_virtual_port; then
  echo "  compile_class_var_virtual: identical stdout ($(tr -d '\r' < "$WORK/out_cr_class_var_virtual.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_class_var_virtual diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped tuple_element_receiver "$REPO/bench/fixtures/compile_tuple_element_receiver" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_tuple_element_receiver.txt")" = "$(printf '%s' "12 bumped 10|1005 bumped 5 7|3 set 1|101|1025|1028 1025|7|1" | tr '|' '\n')" ] \
   && tuple_element_receiver_port; then
  echo "  compile_tuple_element_receiver: identical stdout ($(tr -d '\r' < "$WORK/out_cr_tuple_element_receiver.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_tuple_element_receiver diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped cast_no_narrow "$REPO/bench/fixtures/compile_cast_no_narrow" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_cast_no_narrow.txt")" = "$(printf 'number, int 1\nother, text a\nother, bool true\nother, nothing\nthen (Int32 | Nil)\nelse (Int32 | Nil)\nint 7\nbool false\n7\n8')" ] \
   && cast_no_narrow_port; then
  echo "  compile_cast_no_narrow: identical stdout ($(tr -d '\r' < "$WORK/out_cr_cast_no_narrow.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_cast_no_narrow diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped loop_narrowed_out "$REPO/bench/fixtures/compile_loop_narrowed_out" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_loop_narrowed_out.txt")" = "$(printf 'counted (Int32 | String)\nbroken (Bool | String)\ntried (Bool | Int32 | String)\ncounted (Bool | Int32 | String)\nbroken Bool\ntried (Bool | Int32)\nleft (Int32 | String)')" ] \
   && loop_narrowed_out_port; then
  echo "  compile_loop_narrowed_out: identical stdout ($(tr -d '\r' < "$WORK/out_cr_loop_narrowed_out.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_loop_narrowed_out diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped block_narrowed_out "$REPO/bench/fixtures/compile_block_narrowed_out" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_block_narrowed_out.txt")" = "$(printf 'given (Float64 | String)\ngiven (Bool | Float64)\ngiven (Bool | Float64 | String)\nstopped (Float64 | String)\nstopped (Bool | Float64 | String)\nstopped (Float64 | String)\nnested (Float64 | Int32)\nnested (Bool | Int32)\nasked Nil\nwidened (Int64 | Nil) nil\nwidened (Int64 | String) "s"\ncircled (Int32 | Int64) 12')" ] \
   && block_narrowed_out_port; then
  echo "  compile_block_narrowed_out: identical stdout ($(tr -d '\r' < "$WORK/out_cr_block_narrowed_out.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_block_narrowed_out diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped pointer_of_union "$REPO/bench/fixtures/compile_pointer_of_union" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_pointer_of_union.txt")" = "$(printf '4\nPointer(S | String)\nPointer(Int32 | String)\n5\nfive\nPointer(Int32 | String)\ntrue\n(Int32 | String | Nil)\n(Int32 | String | Nil)\n(Int32 | String | Nil)\nPointer(Char | Float64)\n1.5\nPointer(Char | Float64)\n9\nPointer(Int32)\nPointer(Int32)\nPointer(Int32 | Nil)\nPointer(String)\nPointer(String | Nil)\nPointer(S)\nPointer(S | Nil)\n3\n4')" ] \
   && pointer_of_union_port; then
  echo "  compile_pointer_of_union: identical stdout ($(tr -d '\r' < "$WORK/out_cr_pointer_of_union.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_pointer_of_union diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if unlinked_port; then
  echo "  compile_typed_again: a library the linker does not find has nothing typed again"
else
  echo "  FAIL: compile_typed_again, a missing library: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if late_copies_port; then
  echo "  compile_typed_again: a program whose late defs call or make copies of an inherited def is typed from source again"
else
  echo "  FAIL: compile_typed_again, copies: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if typed_again_port; then
  echo "  compile_typed_again: a channel of a hierarchy is typed once, a closure's variable that a closure in it writes and a local written through its address twice, a refused write three times"
else
  echo "  FAIL: compile_typed_again: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
if prelude_shipped discarded_main "$DISCARDED_DIR" main.iyi && prelude_shipped discarded_closed "$DISCARDED_DIR" closed.iyi \
   && prelude_shipped discarded_twice "$DISCARDED_DIR" twice.iyi && prelude_shipped discarded_retyped "$DISCARDED_DIR" retyped.iyi \
   && prelude_shipped discarded_constant "$DISCARDED_DIR" constant.iyi \
   && discarded_pass_port \
   && prelude_shipped discarded_chain "$DISCARDED_DIR" chain.iyi && discarded_chain_port; then
  echo "  compile_discarded_pass: identical stdout ($(tr -d '\r' < "$WORK/out_cr_discarded_main.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_discarded_pass diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped closed_over "$REPO/bench/fixtures/compile_closed_over" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_closed_over.txt")" = "$(printf '42\n1 five\na\n7\n3!!\n"2" "1"\n30\nnil\n9\n10\n9')" ] \
   && closed_over_port; then
  echo "  compile_closed_over: identical stdout, typed once ($(tr -d '\r' < "$WORK/out_cr_closed_over.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_closed_over diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped is_a_union "$REPO/bench/fixtures/compile_is_a_union" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_is_a_union.txt")" = "$(printf 'closed (Circle | Square)\nclosed\nfalse\nfalse\nclosed (Circle | Square)\nclosed\ntrue\ntrue\nopen Shape\nopen 3\ntrue\nfalse\nclosed (Circle | Square)\nclosed\nfalse\nfalse\nnumber\nnothing\ntrue\n3\n7\nfalse\n2\nNil\n\ntrue\nfalse true true false')" ] \
   && is_a_union_port; then
  echo "  compile_is_a_union: identical stdout ($(tr -d '\r' < "$WORK/out_cr_is_a_union.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_is_a_union diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped union_member_virtual "$REPO/bench/fixtures/compile_union_member_virtual" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_union_member_virtual.txt")" = "$(printf 'number\nfalse\nnone\nanimal\ntrue\nAda\ndog\ntrue\nwoof\n1\nanimal\n2\nnumber\n3\ndog\nanimal nothing dog\ndog\n(Animal | Int32)\n1')" ] \
   && union_member_virtual_port; then
  echo "  compile_union_member_virtual: identical stdout ($(tr -d '\r' < "$WORK/out_cr_union_member_virtual.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_union_member_virtual diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
(cd "$REPO/bench/fixtures/compile_cast_failure" && "$IYI" build -o "$WORK_NATIVE/cr_cast_failure$EXE" main.iyi) > "$WORK/cr_cast_failure.log" 2>&1 || true
"$WORK/cr_cast_failure$EXE" > /dev/null 2> "$WORK/cr_cast_failure.err" || true
if [ "$(grep -o 'Cast from .* failed' "$WORK/cr_cast_failure.err")" = "Cast from Line to Round failed" ] && cast_failure_port; then
  echo "  compile_cast_failure: identical message (Cast from Line to Round failed)"
else
  echo "  FAIL: compile_cast_failure: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped module_union_late "$REPO/bench/fixtures/compile_module_union_late" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_module_union_late.txt")" = "$(printf 'Marked(Int32)\ntagged\nNil\nnone\nMarked(Int32)\nNil\ntagged Round\nplain Nil\nplain Cell(String)')" ] \
   && module_union_late_port; then
  echo "  compile_module_union_late: identical stdout ($(tr -d '\r' < "$WORK/out_cr_module_union_late.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_module_union_late diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped loop_shrinking "$REPO/bench/fixtures/compile_loop_shrinking" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_loop_shrinking.txt")" = "$(printf 'while (Char | Nil) a character or nothing\nat (Char | String | Nil) any\nat (Char | String | Nil) a character or nothing\nelse Nil\nbreak (Char | Nil) a character or nothing\nblock (Char | Nil) a character or nothing\nblock (Char | Nil) a character or nothing\nhead (Char | Int32 | Nil)\nhead (Char | Int32 | Nil)\nhead (Char | Int32 | Nil)\nnext (Char | Int32 | Nil) a number too\nonce (Char | Nil)\nonce (Char | Nil) a character or nothing\nnested (Char | Nil)\nnested (Char | Int32 | Nil)')" ] \
   && loop_shrinking_port; then
  echo "  compile_loop_shrinking: identical stdout ($(tr -d '\r' < "$WORK/out_cr_loop_shrinking.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_loop_shrinking diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped class_var_wide "$REPO/bench/fixtures/compile_class_var_wide" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_class_var_wide.txt")" = "$(printf 'made 1\nmade 50\ntrue\n1 4 9 four five 7\n50 102 156 four five 7\nnil\n1 4 9 four one 9\n50 102 156 four five 7\nnil\n50 102 156 four five 77\n1 4 9 four one 1\n50 102 156 four five 7\n1 4 9 four five 7\n77\n3')" ] \
   && class_var_wide_port; then
  echo "  compile_class_var_wide: identical stdout ($(tr -d '\r' < "$WORK/out_cr_class_var_wide.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_class_var_wide diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped union_free_var "$REPO/bench/fixtures/compile_union_free_var" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_union_free_var.txt")" = "$(printf 'either Float64\neither Int32\neither Array(Int32)\neither Array(Float64)\neither String\neither Int32\nboth Int32 Array(Int32) Int32\nboth Int32 Int32 Int32\nany Array(Int32) String\nany Array(Int32) Array(Int32)\neither Bool\neither Char\neither (Int32 | String)')" ] \
   && union_free_var_port; then
  echo "  compile_union_free_var: identical stdout ($(tr -d '\r' < "$WORK/out_cr_union_free_var.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_union_free_var diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped while_break_value "$REPO/bench/fixtures/compile_while_break_value" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_while_break_value.txt")" = "$(printf '8\nnil\n(Float64 | String | Nil)\n(Float64 | String | Nil)\n(Float64 | String | Nil)\nthree\n1.5\nnil\nleft 1\nleft 2\nleft 3\nleft 1\nleft 2\nleft 3\n3\n7\ndropped 6\nafter 6\n6\ntrue')" ] \
   && while_break_value_port; then
  echo "  compile_while_break_value: identical stdout ($(tr -d '\r' < "$WORK/out_cr_while_break_value.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_while_break_value diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped metaclass_self "$REPO/bench/fixtures/compile_metaclass_self" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_metaclass_self.txt")" = "$(printf '3\nShape\nShape\nshape Shape\n5\nClass\nClass\nClass\n9\nSquare\nShape\nsquare, shape Square\n13\nClass\nClass\nClass\n9\nTile\nShape\nsquare, shape Tile\n13\nClass\nClass\nClass\na shape'\''s\nClass\na square'\''s\nClass\na square'\''s\nClass\nother\nClass\nother\nClass\nClass')" ] \
   && metaclass_self_port; then
  echo "  compile_metaclass_self: identical stdout ($(tr -d '\r' < "$WORK/out_cr_metaclass_self.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_metaclass_self diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped super_named "$REPO/bench/fixtures/compile_super_named" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_super_named.txt")" = "$(printf 'by place\n6\nby place\n6\nboth\nq\nby place\ntext 9 t, named 9 4, text 9 d\nby place\nnumber 9 8, named 9 4, text 9 d')" ] \
   && super_named_port; then
  echo "  compile_super_named: identical stdout ($(tr -d '\r' < "$WORK/out_cr_super_named.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_super_named diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped union_tuple_cast "$REPO/bench/fixtures/compile_union_tuple_cast" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_union_tuple_cast.txt")" = "$(printf 'text\nTuple(Int32 | String | Nil, Bool | Char)\n{1, true}\nTuple(Int32 | String | Nil, Bool | Char)\n{1, true}\n(Proc(Int32, Int32) | Nil)\ntrue\nnil\ntext\nTuple(Int32 | String | Nil, Bool | Char)\n{1, true}\nTuple(Int32 | String | Nil, Bool | Char)\n{"a", '\''c'\''}\n(Proc(Int32, Int32) | Nil)\nfalse\n5\ntext\nTuple(Int32 | String | Nil, Bool | Char)\n{1, true}\nTuple(Int32 | String | Nil, Bool | Char)\n{"a", '\''c'\''}\n(Proc(Int32, Int32) | Nil)\nfalse\nint 7\ntext\ntrue\nTuple(Int32, Char)\n6\nc\nTuple(Int32 | Int64, Char | String)\n{5, '\''c'\''}\n{5, '\''c'\''}\ntext\ntrue\nTuple(Int32, Char)\n6\nc\nTuple(Int32 | Int64, Char | String)\n{6, "s"}\n{6, "s"}\ntext\ntrue\nTuple(Int32, Char)\n6\nc\nTuple(Int32 | Int64, Char | String)\n{6, "s"}\n2')" ] \
   && union_tuple_cast_port; then
  echo "  compile_union_tuple_cast: identical stdout ($(tr -d '\r' < "$WORK/out_cr_union_tuple_cast.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_union_tuple_cast diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped generic_members "$REPO/bench/fixtures/compile_generic_members" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_generic_members.txt")" = "$(printf 'wide Array(Int32)\nwide Array(Int32)\nwide Array(Int32 | String)\nof Char\nwide Array(Int32)\nwide Array(Int32)\nwide Array(Int32 | String)\nwide Nil\nany Array(Char)\nitems Array(Int32)\nitems Array(Int32)\nitems Array(Int32 | String)\nitems Char\nany Int32\nitems Array(Int32)\nitems Array(Int32)\nitems Array(Int32 | String)\nany Array(Char)\nwide Tuple(Array(Int32))\nwide Tuple(Array(Int32), Array(Int32 | String) | Array(Int32))\nwide Tuple(Array(Int32 | String) | Array(Int32))\nany Tuple(Array(Int32), Char)\nwide Array(Int32)\nwide Array(Int32)\nany Array(Char)\nnested Array(Array(Int32))\nnested Array(Array(Int32 | String))\nany Array(Array(Char))\nnested Nil\ntable Hash(Int32, Int32)\ntable Hash(Int32 | String, Int32)\nany Hash(Int32, Char)\ntable Int32\npets Array(Dog)\nany Array(Animal)\nany Array(Animal)\nbarks Array(Barks)\nbarks Nil\nanimals DogCrate\nanimals Crate(Animal)\nwide Array(Int32)\nitems Array(Int32)\nitems Array(Int32)\nwide Array(Int32 | String)\nitems Array(Int32 | String)\nitems Array(Int32 | String)\nany Char\nitems Char\nany Char\nwide Nil\nany Nil\nany Nil\ngives String\ngives String\nno proc\nwide\ntakes an Int32\ntakes an Int32\nother\nproc\nitems')" ] \
   && generic_members_port; then
  echo "  compile_generic_members: identical stdout ($(tr -d '\r' < "$WORK/out_cr_generic_members.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_generic_members diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if defs_alike_port; then
  echo "  compile_defs_alike: the port's own stdout ($(tr -d '\r' < "$WORK/out_iyi_defs_alike.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_defs_alike: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped overload_order "$REPO/bench/fixtures/compile_overload_order" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_overload_order.txt")" = "$(printf 'any 1 2\nany a b\nunderscore\nunderscore\n{1, 3} NamedTuple(b: String)\nbase\nbase\nbase\nsub\nsub of Int32\nby 2\nat 1')" ] \
   && overload_order_port; then
  echo "  compile_overload_order: identical stdout ($(tr -d '\r' < "$WORK/out_cr_overload_order.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_overload_order diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped restriction_kinds "$REPO/bench/fixtures/compile_restriction_kinds" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_restriction_kinds.txt")" = "$(printf 'any Square\nclosed Circle\nclosed (Circle | Line)\nclosed Line\nany Tuple(Square)\nclosed Tuple(Circle, Line)\nany Tuple(Circle, Square)\nclosed Tuple(Line)\nany NamedTuple(a: Square)\nclosed NamedTuple(a: Circle, b: Line)\nany NamedTuple(a: Circle, b: Square)\n1 UInt8\n1 UInt8\nHigh Tone\nHigh Tone\n{1, "a"} Tuple(UInt8, String)\nNamedTuple(a: UInt8, b: String) NamedTuple(a: UInt8, b: String)\nvalue\nvalue\nvalue\nstruct\nstruct\nvalue\nfalse\nother\ntrue\nstruct\nfalse\nother')" ] \
   && restriction_kinds_port; then
  echo "  compile_restriction_kinds: identical stdout ($(tr -d '\r' < "$WORK/out_cr_restriction_kinds.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_restriction_kinds diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped loop_redispatch "$REPO/bench/fixtures/compile_loop_redispatch" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_loop_redispatch.txt")" = "$(printf 'point\nnumber false\noff Bool number false\nnumber false\nnumber 1.5\non (Float64 | Int64 | Point) number 3\non (Float64 | Int64 | Point) number 3\nnothing\nafter (Point | Nil) nothing\nafter (Point | Nil) point\nquiet')" ] \
   && loop_redispatch_port; then
  echo "  compile_loop_redispatch: identical stdout ($(tr -d '\r' < "$WORK/out_cr_loop_redispatch.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_loop_redispatch diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if initializer_closures_port; then
  echo "  compile_initializer_closures: the port's own stdout ($(tr -d '\r' < "$WORK/out_iyi_initializer_closures.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_initializer_closures: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if assigned_tests_port; then
  echo "  compile_assigned_tests: the port's own stdout ($(tr -d '\r' < "$WORK/out_iyi_assigned_tests.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_assigned_tests: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if late_narrowing_port; then
  echo "  compile_late_narrowing: the port's own stdout ($(tr -d '\r' < "$WORK/out_iyi_late_narrowing.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_late_narrowing: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped dead_ends "$REPO/bench/fixtures/compile_dead_ends" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_dead_ends.txt")" = "$(printf 'before\n1\n13\n1\n23\n23\n43\n30\nzero\n1\n9\n10\n11\nleft\nstays c Char\nout c 1\nout c 0\nInt32\nString')" ] \
   && dead_ends_port; then
  echo "  compile_dead_ends: identical stdout ($(tr -d '\r' < "$WORK/out_cr_dead_ends.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_dead_ends diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
for part in call block; do
  rm -f "$WORK/why"
  if prelude_shipped "dead_end_$part" "$REPO/bench/fixtures/compile_dead_ends" "$part.iyi" \
     && [ "$(tr -d '\r' < "$WORK/out_cr_dead_end_$part.txt")" = 'after 5' ] && dead_end_port "$part"; then
    echo "  compile_dead_ends/$part: identical stdout"
  else
    echo "  FAIL: compile_dead_ends/$part diverged: $(cat "$WORK/why" 2>/dev/null)"
    status=1
  fi
done
rm -f "$WORK/why"
if prelude_shipped dead_block_closured "$REPO/bench/fixtures/compile_dead_block_closured" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_dead_block_closured.txt")" = "$(printf '(Float64 | Int32)\n2.5\n0\n1')" ] \
   && dead_block_closured_port; then
  echo "  compile_dead_block_closured: identical stdout"
else
  echo "  FAIL: compile_dead_block_closured diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped block_closures "$REPO/bench/fixtures/compile_block_closures" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_block_closures.txt")" = "$(printf '(Int32 | String) 2\n(Int32 | String) w\n(Int32 | String) 2\n(Int32 | String) w\n(Float64 | Nil) \ntrue 1\ntrue 2\n(Float64 | Nil) 1.5\nfalse 1\nfalse 2\n1\n4\n4\n(Char | Int32) c\n(Char | Int32) 1\n(Char | Int32) 1\n(Char | Int32) 2\n(Int32 | String | Nil) 1\n(Int32 | String | Nil) 1\ns\n(Int32 | String | Nil) x\n(Int32 | String | Nil) x\ns')" ] \
   && block_closures_port; then
  echo "  compile_block_closures: identical stdout ($(tr -d '\r' < "$WORK/out_cr_block_closures.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_block_closures diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_defer "$REPO/bench/fixtures/compile_macro_defer" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_defer.txt")" = "$(printf 'call\ncall, end\ncall, left\nlate site, opened\nlate site, end\nlate site, left\nif, end\nif, left\n1\nfor, end\nfor 2, left\nfor 1, left\nfor 0, left\nopened\nnested, middle\ntwo, between\nnested, end\ntwo, second\ntwo, first\nonly, left\nnested, left\n2\nreturned, left\nreturned, end\nreturned, left\nearly\nlate\nround 1, left\nround 2\nround 2, left\nround 3, left\n3\n1\ns1\nwidened, left\ns1\nblock 1\nblock 1, left\nblock 2, left\nblock 3\nblock 3, left\nbranch\nbranch, end\nbranch, left\nafter the branch\nafter the branch\nvalue, left\n6\nvalue, left\nprogram branch, end\nprogram branch, left\nprogram, end\npanics, left\n1\npanics, left\ntrue\nprogram site, left\nprogram, left')" ] \
   && macro_defer_port; then
  echo "  compile_macro_defer: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_defer.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_macro_defer diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped enum_macro_members "$REPO/bench/fixtures/compile_enum_macro_members" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_enum_macro_members.txt")" = "$(printf '2\n11\n12\n21\ntrue\nfalse\nWhite\n8\n13\nRead | Write')" ] \
   && enum_macro_members_port; then
  echo "  compile_enum_macro_members: identical stdout ($(tr -d '\r' < "$WORK/out_cr_enum_macro_members.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_enum_macro_members diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped extend_generic "$REPO/bench/fixtures/compile_extend_generic" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_extend_generic.txt")" = "$(printf '[3]\n4\nInt32\n[4]\n4\n[5]\n1\nString\nhello c!\nhello a!hello b!')" ] \
   && extend_generic_port; then
  echo "  compile_extend_generic: identical stdout ($(tr -d '\r' < "$WORK/out_cr_extend_generic.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_extend_generic diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped generic_supertraits "$REPO/bench/fixtures/compile_generic_supertraits" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_generic_supertraits.txt")" = "$(printf '42\ntext!\ntrue')" ] \
   && generic_supertraits_port; then
  echo "  compile_generic_supertraits: identical stdout ($(tr -d '\r' < "$WORK/out_cr_generic_supertraits.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_generic_supertraits diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped c_struct_bodies "$REPO/bench/fixtures/compile_c_struct_bodies" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_c_struct_bodies.txt")" = "$(printf '7\nInt16\n0\n12\n4\n10\n1069547520\n4')" ] \
   && c_struct_bodies_port; then
  echo "  compile_c_struct_bodies: identical stdout ($(tr -d '\r' < "$WORK/out_cr_c_struct_bodies.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_c_struct_bodies diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped nil_constants "$REPO/bench/fixtures/compile_nil_constants" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_nil_constants.txt")" = "$(printf 'true\ntrue\ntrue\n3\ntrue\ntrue')" ] \
   && nil_constants_port; then
  echo "  compile_nil_constants: identical stdout ($(tr -d '\r' < "$WORK/out_cr_nil_constants.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_nil_constants diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped alias_reopened "$REPO/bench/fixtures/compile_alias_reopened" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_alias_reopened.txt")" = "$(printf '1\n2\n6\ntrue')" ] \
   && alias_reopened_port; then
  echo "  compile_alias_reopened: identical stdout ($(tr -d '\r' < "$WORK/out_cr_alias_reopened.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_alias_reopened diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_type_facts "$REPO/bench/fixtures/compile_macro_type_facts" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_type_facts.txt")" = "$(printf 'Shared Base Reference Object\n3\n[1, 2]\n0\n[Int32]\n[K, V]\n7\nNumberLiteral 5\nTypeNode Item\nNumberLiteral 5\nPath Item\n52\n52\n53\n53\n1\n-1\n1\n[Int32, Tuple(Char, Bool)]\n(Array(Int32) | Nil)')" ] \
   && macro_type_facts_port; then
  echo "  compile_macro_type_facts: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_type_facts.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_macro_type_facts diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped typed_constants "$REPO/bench/fixtures/compile_typed_constants" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_typed_constants.txt")" = "$(printf 'Int64\n1.0\n11\n["a", "b"]\nInt32\n2\ntrue\n9\n200\nUInt8\nInt16\n4')" ] \
   && typed_constants_port; then
  echo "  compile_typed_constants: identical stdout ($(tr -d '\r' < "$WORK/out_cr_typed_constants.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_typed_constants diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_rewritten "$REPO/bench/fixtures/compile_macro_rewritten" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_rewritten.txt")" = "$(printf '3\nbox\n1\n2\nNamedTuple(z: Int32)\n3\nsmall\n2\n3\nbig\n6\n7\n6\n[2, 1]\n3\n1..5\n[1, 2]\n12\n12\ndo\n  {%% if true %%}\n    1\n  {%% end %%}\n  {{ 3 }}\n  {%%\n    x = 1\n    y = 2\n  %%}\n  {%% unless false %%}5{%% else %%}6{%% end %%}\nend\ndo\n  puts({ {1, 2} => 3 }, {\n    one: 1,\n\n    two: 2,\n  })\n\n  1\n\n\n  def f(x : Int32 = 1, @[Tag] to y : Int32 = 2) : Nil forall T\n  end\nend')" ] \
   && macro_rewritten_port; then
  echo "  compile_macro_rewritten: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_rewritten.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_macro_rewritten diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_argument_dropped "$REPO/bench/fixtures/compile_macro_argument_dropped" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_argument_dropped.txt")" = "$(printf 'Item.count\nItem.new(4)\nnone\nItem.count\n3')" ] \
   && macro_argument_dropped_port; then
  echo "  compile_macro_argument_dropped: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_argument_dropped.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_macro_argument_dropped diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_parameters "$REPO/bench/fixtures/compile_macro_parameters" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_parameters.txt")" = "$(printf 'Point\n2\nPoint\nUInt8\nArray(Int32)\nChar\n["Int32Int32", "Int32Int32"]\nBoolBool\nInt32\nString\n3')" ] \
   && macro_parameters_port; then
  echo "  compile_macro_parameters: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_parameters.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_macro_parameters diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped hooked_macro_bodies "$REPO/bench/fixtures/compile_hooked_macro_bodies" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_hooked_macro_bodies.txt")" = "$(printf 'Made\na\nb\n3\n[]\n5\n1\n2\n3\n4\ny')" ] \
   && hooked_macro_bodies_port; then
  echo "  compile_hooked_macro_bodies: identical stdout ($(tr -d '\r' < "$WORK/out_cr_hooked_macro_bodies.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_hooked_macro_bodies diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_type_layout "$REPO/bench/fixtures/compile_macro_type_layout" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_type_layout.txt")" = "$(printf '64 bits\n1\n4\n2\n4\n8\n16\n8\n8\n8\n8\n1\n16\n16\n32\n32\n16\n16\n8\n4\n8\n32\n4\n5\n4\n2\n8\n16\n1\n16\n32\n32\n16\n1\nbinary\nbinary\nunary\nunary\nliteral\nliteral\nnode\nnode')" ] \
   && macro_type_layout_port; then
  echo "  compile_macro_type_layout: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_type_layout.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_macro_type_layout diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_external_names "$REPO/bench/fixtures/compile_macro_external_names" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_external_names.txt")" = "$(printf '20\n6\n9\n3\nby,first')" ] \
   && macro_external_names_port; then
  echo "  compile_macro_external_names: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_external_names.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_macro_external_names diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped impl_annotations "$REPO/bench/fixtures/compile_impl_annotations" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_impl_annotations.txt")" = "$(printf '4\n6\n7\nNamed name untagged\nNamed size 5\nItem first untagged')" ] \
   && impl_annotations_port; then
  echo "  compile_impl_annotations: identical stdout ($(tr -d '\r' < "$WORK/out_cr_impl_annotations.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_impl_annotations diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped case_it "$REPO/bench/fixtures/compile_case_it" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_case_it.txt")" = "$(printf 'inner 3\nouter 2\ninner 6\nouter 2\ninner nil\nouter 2\nouter 1 11\nouter 2 2\n100\n3\ntrue\n3\nnil\n7\n8\n21\n1\nfour\n4\n4\nmore 3\nthree 3\nless 1')" ] \
   && case_it_port; then
  echo "  compile_case_it: identical stdout ($(tr -d '\r' < "$WORK/out_cr_case_it.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_case_it diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if closure_carried_port; then
  echo "  compile_closure_carried: the port's own stdout ($(tr -d '\r' < "$WORK/out_iyi_closure_carried.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_closure_carried: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if passing_blocks_port; then
  echo "  compile_late_closure_reads/passing: the port's stdout is the shipped build's at both tiers, and the six blocks and three literals that may be kept are refused ($(tr -d '\r' < "$WORK/out_iyi_passing_blocks.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_late_closure_reads/passing: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if out_locals_port; then
  echo "  compile_out_locals: identical stdout ($(tr -d '\r' < "$WORK/out_cr_out_locals.txt" | tr '\n' ' ')), and three refusals with hosted's words"
else
  echo "  FAIL: compile_out_locals: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if branch_names_port; then
  echo "  compile_branch_names: a block in a later branch writes the name an earlier one set, at both tiers ($(wc -l < "$WORK/out_iyi_branch_names.txt" | tr -d ' ') lines)"
else
  echo "  FAIL: compile_branch_names: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped own_faults "$REPO/bench/fixtures/compile_own_faults" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_own_faults.txt")" = "$(printf 'base 7 Int32\nbase 7 Int32\na\na\nw\n1\nspawned\nshape\n1\n2\n3\nnil')" ] \
   && own_faults_port; then
  echo "  compile_own_faults: identical stdout"
else
  echo "  FAIL: compile_own_faults diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if late_closure_reads_port; then
  echo "  compile_late_closure_reads: the port's own stdout ($(tr -d '\r' < "$WORK/out_iyi_late_closure_reads.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_late_closure_reads: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped loop_captures "$REPO/bench/fixtures/compile_loop_captures" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_loop_captures.txt")" = "$(printf 'Array(Int32)\nblock String s2\nloop (Int32 | String | Nil) s3\nloop (Int32 | String | Nil) s3\nloop (Int32 | String | Nil) s3\ncondition (Int32 | String) s2\ncondition (Int32 | String) 1\nliteral String s2\nliteral String s3\nouter (Int32 | String | Nil) 1\nouter (Int32 | String | Nil) s2\nouter (Int32 | String | Nil) s3\n-1\n0\n2\n4\n0\n4\n4\nsunk String f\nsunk String f\n2\ncleanup s2\n2\ncleanup s3\n2\n1\n3\nfed (Int32 | String | Nil) s2\nfed (Int32 | String | Nil) s2\n0\n215')" ] \
   && loop_captures_port; then
  echo "  compile_loop_captures: identical stdout ($(tr -d '\r' < "$WORK/out_cr_loop_captures.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_loop_captures diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped union_members_free "$REPO/bench/fixtures/compile_union_members_free" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_union_members_free.txt")" = "$(printf 'no element (Array(Int32) | String)\n-1\n0 (Array(Int32) | String) (Array(Int32) | String)\none (Array(Int32) | String) (Array(Int32) | String)\nbase rest (Array(Int32) | String)\nInt32 of Array(Int32)\n2\n1 (Array(Int32) | String) (Array(Int32) | String)\none (Array(Int32) | String) (Array(Int32) | String)\nbase Int32 Array(Int32)\nInt32 of (Array(Int32) | Int32)\nInt32 of Array(Int32)\nno element (Array(Char) | Hash(Int32, Int32))\n1 Int32 Hash(String, Int32)\none Char Pr(Char)\nInt32 of Array(Int32)\n[1, 1]')" ] \
   && union_members_free_port; then
  echo "  compile_union_members_free: identical stdout ($(tr -d '\r' < "$WORK/out_cr_union_members_free.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_union_members_free diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped pointer_union "$REPO/bench/fixtures/compile_pointer_union" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_pointer_union.txt")" = "$(printf '(Int32 | Node | String)\n5\n(Int32 | Node | String)\nstr\n(Int32 | Node | String)\nnode\n9\nchanged\nother\ncopy 4\nhash 4\narray 8\n3\n4\n8\n7\n1\n8\n8\n10\n(Pointer(Int32) | Pointer(String))\nfalse\ntrue\nt1\n(Pointer(Int32) | Pointer(String))\nfalse\ntrue\n40\n41\n50\n41\n51\n7\nseven\n60\n61\n60\nfalse\n70\n71\nB\nB')" ] \
   && pointer_union_port; then
  echo "  compile_pointer_union: identical stdout ($(tr -d '\r' < "$WORK/out_cr_pointer_union.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_pointer_union diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped untyped_reached "$REPO/bench/fixtures/compile_untyped_reached" main.iyi; then
  "$WORK/cr_untyped_reached$EXE" > /dev/null 2> "$WORK/cr_untyped_reached.err" || true
fi
grep -o "can't execute .*" "$WORK/cr_untyped_reached.err" 2>/dev/null | tr -d '\r' > "$WORK/cr_untyped_reached.said" || true
if [ "$(wc -l < "$WORK/cr_untyped_reached.said" | tr -d ' ')" = 7 ] && untyped_reached_port; then
  echo "  compile_untyped_reached: seven panics with the shipped build's words ($(head -1 "$WORK/cr_untyped_reached.said"))"
else
  echo "  FAIL: compile_untyped_reached: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if constant_cycle_port; then
  echo "  compile_constant_cycle: made once, or a panic that names the constants"
else
  echo "  FAIL: compile_constant_cycle: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if thread_local_start_port; then
  echo "  compile_thread_local_start: the port's own stdout ($(tr -d '\r' < "$WORK/out_iyi_thread_local_start.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_thread_local_start: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
late_shipped=1
for route in $LATE_ROUTES; do
  prelude_shipped "late_$route" "$REPO/bench/fixtures/compile_late_answers" "$route.iyi" || late_shipped=0
done
if [ "$late_shipped" -eq 1 ] && late_answers_port; then
  echo "  compile_late_answers: identical stdout for $LATE_ROUTES"
else
  echo "  FAIL: compile_late_answers: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
if late_grown_port; then
  echo "  compile_late_grown: the port's own stdout for $GROWN_ROUTES"
else
  echo "  FAIL: compile_late_grown: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
if class_var_pointer_port; then
  echo "  compile_class_var_pointer: the port's own stdout ($(tr -d '\r' < "$WORK/out_iyi_class_var_pointer.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_class_var_pointer: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if nil_answer_apart_port; then
  echo "  compile_nil_answer/hosted_apart: the port answers nil where the shipped build takes what the def ends in"
else
  echo "  FAIL: compile_nil_answer/hosted_apart: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_block_writes "$REPO/bench/fixtures/compile_macro_block_writes" main.iyi && macro_block_writes_port; then
  echo "  compile_macro_block_writes: identical stdout ($(tr -d '\r' < "$WORK/out_iyi_macro_block_writes.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_macro_block_writes: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if initializer_names_port; then
  echo "  compile_initializer_names: each value its own ($(tr -d '\r' < "$WORK/out_iyi_initializer_names.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_initializer_names: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if defer_jumps_port; then
  echo "  compile_defer_jumps: what the cleanup wrote ($(tr -d '\r' < "$WORK/out_iyi_defer_jumps.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_defer_jumps: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if kept_turns_port; then
  echo "  compile_kept_turns: the port's stdout is the shipped build's with the locals declared before their loops ($(tr -d '\r' < "$WORK/out_iyi_kept_turns.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_kept_turns: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped trait_below "$REPO/bench/fixtures/compile_trait_below" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_trait_below.txt")" = "$(printf 'drawn [ok] true false false\nsized 11 true true true true\nplain hi false false false\nsized 11 true true true true\n3\n[ok] <vol> - <w>\n<vol>\n11\ntrue\n<vol>\n11\n[0, 3]\n3\nArray(Drawn)\nDrawn\n[ok].\n[false, true]\n[0, 8]\n["dry", "pulled 8"]\ntrue\ntrue\n[true, false]\nNil\nno source\n')" ] \
   && trait_below_port; then
  echo "  compile_trait_below: identical stdout ($(tr -d '\r' < "$WORK/out_cr_trait_below.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_trait_below diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped trait_nobody "$REPO/bench/fixtures/compile_trait_nobody" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_trait_nobody.txt")" = "$(printf '0\nnone\nnobody\n4\nfive\nnil\n[]\ntrue\nno shape\nnone\n9\n9\n9\n9\n9\n')" ] \
   && trait_nobody_port; then
  echo "  compile_trait_nobody: identical stdout ($(tr -d '\r' < "$WORK/out_cr_trait_nobody.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_trait_nobody diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped class_methods "$REPO/bench/fixtures/compile_class_methods" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_class_methods.txt")" = "$(printf 'models_1\nusers_1\nusers_1_admin\nusers_1_admin\nusers_1\nmodels_1\nmodels_1.id users_1.id users_1_admin.id! level \nusers_1_admin.id!\nlevel\nmodels_1,users_1,users_1_admin')" ] \
   && class_methods_port; then
  echo "  compile_class_methods: identical stdout ($(tr -d '\r' < "$WORK/out_cr_class_methods.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_class_methods diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped generic_holds "$REPO/bench/fixtures/compile_generic_holds" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_generic_holds.txt")" = "$(printf '2\n6\n8\nnil\n1\nmoo\n...\nmoo!\nmoo!\n5\n-1\nfalse\n8\n15\n9\nc\n9\n1\ntrue\n9')" ] \
   && generic_holds_port; then
  echo "  compile_generic_holds: identical stdout ($(tr -d '\r' < "$WORK/out_cr_generic_holds.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_generic_holds diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped defer_in_spawn "$REPO/bench/fixtures/compile_defer_in_spawn" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_defer_in_spawn.txt")" = "$(printf 'true\n["work", "cleanup"]\n3\nbye 6\n6\n11')" ] \
   && defer_in_spawn_port; then
  echo "  compile_defer_in_spawn: identical stdout ($(tr -d '\r' < "$WORK/out_cr_defer_in_spawn.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_defer_in_spawn diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped recursive_dispatch "$REPO/bench/fixtures/compile_recursive_dispatch" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_recursive_dispatch.txt")" = "$(printf '8\n(1 + max(5, (3 + 4)))\n0\n[8, 4]\n["(1 + max(5, (3 + 4)))", "4"]\n[shape|shape]\n[[shape|shape]|shape|[]]\n6.5\nshape')" ] \
   && recursive_dispatch_port; then
  echo "  compile_recursive_dispatch: identical stdout ($(tr -d '\r' < "$WORK/out_cr_recursive_dispatch.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_recursive_dispatch diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped class_bodies "$REPO/bench/fixtures/compile_class_bodies" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_class_bodies.txt")" = "$(printf 'All\n1\n0\nred\nblueish\n2\nredblueish!\n0\n2\nxX\nxX\nInt64\nBuffer')" ] \
   && class_bodies_port; then
  echo "  compile_class_bodies: identical stdout ($(tr -d '\r' < "$WORK/out_cr_class_bodies.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_class_bodies diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped recursive_alias "$REPO/bench/fixtures/compile_recursive_alias" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_recursive_alias.txt")" = "$(printf '(Array(Tree) | Int32)\n(Array(Tree) | Int32)\n(Array(Tree) | Int32)\n(Array(Tree) | Int32)\nTuple(Tree, Int32)\nNamedTuple(a: Tree)\nTuple(Array(Tree) | Int32, Int32)\nint 1\narray 2\n10\n[1 [2 [3 4]]]\ntrue\nfalse\n(Array(Tree) | Int32)\n(Array(Tree) | Int32)\nArray(Tree)\n3\n[1 [2 [3 4]] []]\n3\n0\n2')" ] \
   && recursive_alias_port; then
  echo "  compile_recursive_alias: identical stdout ($(tr -d '\r' < "$WORK/out_cr_recursive_alias.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_recursive_alias diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
endless_ok=1
for f in nilable through order; do
  refusal_shipped "recursive_alias_endless_$f" "$REPO/bench/fixtures/compile_recursive_alias_endless" "$f.iyi" prelude || endless_ok=0
done
if prelude_shipped recursive_alias_union "$REPO/bench/fixtures/compile_recursive_alias_union" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_recursive_alias_union.txt")" = "$(printf '[1, nil]\n1\nnil\ntrue\ntrue\ntrue\n1\n\nint\nnil\n1\nnil\n[1, nil]\nArray(Array(Shallow | Nil) | Int32 | Nil)\n(Array(Shallow | Nil) | Int32 | Nil)\n(Array(Shallow | Nil) | Int32)\n1\n(Array(Shallow | Nil) | Int32)\nInt32\n1\ntrue\nfalse\ntrue\nfalse\n[Int32, Nil]\n1\n2\n(Hash(String, Keyed | Nil) | Int32 | Nil)\n3\n(Array(Text | Nil) | Int32 | String | Nil)\n[7]\n0\nArray(Metas.class)\nMetas\n[1, [2]]\nArray(Val)\ntrue\nArray(Array(Val))\nArray(Val)\nArray(Val)\nVal\nArray(Named)\nArray(Array(Named))\nNamed\nArray(Named)\nclass\nvalue\nvalue\nLeaf\nLeaf\nLeaf\ntrue\nClass\nClass')" ] \
   && [ "$endless_ok" -eq 1 ] && recursive_alias_union_port; then
  echo "  compile_recursive_alias_union: identical stdout, the three endless aliases refused in hosted's words"
else
  echo "  FAIL: compile_recursive_alias_union diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if refusal_shipped recursive_alias_value_refused "$REPO/bench/fixtures/compile_recursive_alias_value_refused" main.iyi prelude \
   && prelude_shipped recursive_alias_value "$REPO/bench/fixtures/compile_recursive_alias_value" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_recursive_alias_value.txt")" = "$(printf '0\ntrue\nArray(Nest)\n[]\ntrue\ntrue\nNest\n[[[]]]\n[1]\n0\nfalse\ntrue\nno\ntrue\nArray(Nest)\nArray(Other)\n{1, []}\n1\n0\n2\n1\n[]\nNamedTuple(n: Int32, kids: Array(Row))\n2\n0\n{"a" => {"b" => {}}}\n1\n["b"]\n1\n5\n1\n1\n64\n8\n16\ntrue\ntrue\ntrue\n(Proc((Call | Nil), Nil) | Nil)\nProc((Proc((Call | Nil), Nil) | Nil), Nil)')" ] \
   && recursive_alias_value_port; then
  echo "  compile_recursive_alias_value: identical stdout, the missing method refused in hosted's words"
else
  echo "  FAIL: compile_recursive_alias_value diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
declared_ok=1
for f in $AD_REFUSED; do
  refusal_shipped "alias_declared_$f" "$AD_DIR" "$f.iyi" prelude || declared_ok=0
done
if prelude_shipped alias_declared "$AD_DIR" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_alias_declared.txt")" = "$(printf '1\n%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16)" ] \
   && [ "$declared_ok" -eq 1 ] && alias_declared_port; then
  echo "  compile_alias_declared: identical stdout, the eleven declarations that leave the alias out refused in hosted's words"
else
  echo "  FAIL: compile_alias_declared diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if alias_self_pointer_port; then
  echo "  compile_alias_self_pointer: an alias that points at itself is one word"
else
  echo "  FAIL: compile_alias_self_pointer diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped recursive_struct_ok "$RS_DIR" ok.iyi && [ "$(tr -d '\r' < "$WORK/out_cr_recursive_struct_ok.txt")" = "$(printf '7\n10')" ] \
   && refusal_shipped recursive_struct_trait "$RS_DIR" trait.iyi prelude && refusal_shipped recursive_struct_base "$RS_DIR" base.iyi prelude \
   && refusal_shipped recursive_struct_tuple "$RS_DIR" tuple.iyi prelude && refusal_shipped recursive_struct_alias "$RS_DIR" alias.iyi prelude \
   && recursive_struct_port; then
  echo "  compile_recursive_struct: the struct behind an array is built, the four that hold themselves are refused in hosted's words"
else
  echo "  FAIL: compile_recursive_struct diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped recursive_block "$REPO/bench/fixtures/compile_recursive_block" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_recursive_block.txt")" = "$(printf '[3, 2, 1, 0]\n[2, 3, 5, 7, 11, 13, 17, 19]\n0\n0\n10\n30\nStream(Int32)\n0\ntrue\n7\nfalse')" ] \
   && recursive_block_port; then
  echo "  compile_recursive_block: identical stdout ($(tr -d '\r' < "$WORK/out_cr_recursive_block.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_recursive_block diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped abstract_generic "$REPO/bench/fixtures/compile_abstract_generic" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_abstract_generic.txt")" = "$(printf '2\n{11, {22, 33}}\n["a", "b", "c"]\n50\nNamedTuple(name: String, at: Int32)\n{"1" => [1, 1], "2" => [2]}\n["p", "q"]')" ] \
   && abstract_generic_port; then
  echo "  compile_abstract_generic: identical stdout ($(tr -d '\r' < "$WORK/out_cr_abstract_generic.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_abstract_generic diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped unpacked_scope "$REPO/bench/fixtures/compile_unpacked_scope" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_unpacked_scope.txt")" = "$(printf '7\n4\n[{3, 4}, {1, 2}]\n2\nx\n3\ny\nouter\nString\n["x1", "y2"]\nouter\n[2, 4]\nouter\n11x 12y 1\nx\n21x 22y 2\ny\nouter\n[2, 3]\nouter\nchanged\nx y 7\n3\n1x 2y 0\n2x 3y 1\n["a3", "b7"] 2\nv\n6\n5\n4\n5')" ] \
   && unpacked_scope_port; then
  echo "  compile_unpacked_scope: identical stdout ($(tr -d '\r' < "$WORK/out_cr_unpacked_scope.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_unpacked_scope diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if kept_block_parameters_port; then
  echo "  compile_kept_block_parameters: the port's own stdout ($(tr -d '\r' < "$WORK/out_iyi_kept_block_parameters.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_kept_block_parameters: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped captured_unpack "$REPO/bench/fixtures/compile_captured_unpack" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_captured_unpack.txt")" = "$(printf '3x\n3\n3\nx\nearly\n(Int32 | String)\n3\nx\n5\nx0\nx3\nx6\n["go2", "go", "gogo"]\n["b2", "a1"]\n[{2, "b"}]\n["p0", "q1"]\n["p", "qq"]')" ] \
   && captured_unpack_port; then
  echo "  compile_captured_unpack: identical stdout ($(tr -d '\r' < "$WORK/out_cr_captured_unpack.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_captured_unpack diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped typeof_noreturn "$REPO/bench/fixtures/compile_typeof_noreturn" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_typeof_noreturn.txt")" = "$(printf 'NoReturn\nNoReturn\nNoReturn\nInt32\n1\nNoReturn\nfalse\ntrue\nNoReturn\nNoReturn\nInt32\n7')" ] \
   && typeof_noreturn_port; then
  echo "  compile_typeof_noreturn: identical stdout ($(tr -d '\r' < "$WORK/out_cr_typeof_noreturn.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_typeof_noreturn diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped block_missing_params "$REPO/bench/fixtures/compile_block_missing_params" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_block_missing_params.txt")" = "$(printf '3\n4\n-5\n6\n8\n1\n[3, 1, 2]\n2')" ] \
   && block_missing_params_port; then
  echo "  compile_block_missing_params: identical stdout ($(tr -d '\r' < "$WORK/out_cr_block_missing_params.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_block_missing_params diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped closured_param "$REPO/bench/fixtures/compile_closured_param" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_closured_param.txt")" = "$(printf '[1]\n(Array(Int32) | Array(String))\n1\ntext\ntext\n[1.5]\n[1]\n["qq3one7three2", "r3one7three1"]\ns\n(Int32 | String)\n[1]\nArray(Int32)')" ] \
   && closured_param_port; then
  echo "  compile_closured_param: identical stdout ($(tr -d '\r' < "$WORK/out_cr_closured_param.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_closured_param diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped block_next_scope "$REPO/bench/fixtures/compile_block_next_scope" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_block_next_scope.txt")" = "$(printf '[0]\nInt32\nInt32\n[7]\nInt32\nInt32\n9\n12')" ] \
   && block_next_scope_port; then
  echo "  compile_block_next_scope: identical stdout ($(tr -d '\r' < "$WORK/out_cr_block_next_scope.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_block_next_scope diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped primitive_def "$REPO/bench/fixtures/compile_primitive_def" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_primitive_def.txt")" = "$(printf '42\n:"a b"\ntrue')" ] \
   && primitive_def_port; then
  echo "  compile_primitive_def: identical stdout ($(tr -d '\r' < "$WORK/out_cr_primitive_def.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_primitive_def diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped yielded_proc "$REPO/bench/fixtures/compile_yielded_proc" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_yielded_proc.txt")" = "$(printf '["n1", "n2", "aaaaa"]\n3\n[101, 102, 700, 800]\n[11, 12]\n[10, 20]\n["1", "2"]\n4\n["k32"]')" ] \
   && yielded_proc_port; then
  echo "  compile_yielded_proc: identical stdout ($(tr -d '\r' < "$WORK/out_cr_yielded_proc.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_yielded_proc diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped named_primitive "$REPO/bench/fixtures/compile_named_primitive" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_named_primitive.txt")" = "$(printf '3.0\n4.75\n3.0\n25.0\n12.5')" ] \
   && named_primitive_port; then
  echo "  compile_named_primitive: identical stdout ($(tr -d '\r' < "$WORK/out_cr_named_primitive.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_named_primitive diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped mixed_index "$REPO/bench/fixtures/compile_mixed_index" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_mixed_index.txt")" = "$(printf '5\nInt32\ns\n(Char | String)\nh\nlarge\n6\n[5, 6]\n5\n7\nInt32\ntuple\n(Char | String)\nn\n3\nx\n{7, "x"}\n7\n1\nx\n2\n3\n1\n2\n{1, "a"}\n{"a", 2.5}\n{1, "a"}\n{"a", 2.5}\n{}\nTuple(Float64, Point)\n9')" ] \
   && mixed_index_port; then
  echo "  compile_mixed_index: identical stdout ($(tr -d '\r' < "$WORK/out_cr_mixed_index.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_mixed_index diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped block_tuple "$REPO/bench/fixtures/compile_block_tuple" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_block_tuple.txt")" = "$(printf '['\''a'\'', '\''b'\'', '\''c'\'']\n[1, 3, 2]\n["1a", "3b", "2c"]\na3b2c\n3\n['\''a'\'', '\''b'\'', '\''c'\'']\n[nil, '\''b'\'', '\''c'\'']\nArray(Char | Int32)\n['\''a'\'', '\''b'\'', '\''c'\'']\n1a 3b 2c nil\n[{2, '\''c'\''}]\n[{3, '\''b'\''}, {2, '\''c'\''}]\ntrue\n2\n{3, '\''b'\''}\n33\n[{3, '\''b'\''}, {2, '\''c'\''}, {1, '\''a'\''}]\n{1, '\''a'\''}\n["true [\\"a1\\", \\"b3\\"]", "false [\\"c2\\"]"]\n{'\''a'\'' => [1, 1], '\''b'\'' => [3, 3], '\''c'\'' => [2, 2]}\n01 13 22 \n[0, 3, 4]\n["x", "yy"]\n[27, 62]\n[-1, -2]\n["a3", "b7"]\na{1, 2} b{3, 4} {"b" => {3, 4}}\n["a{1, 2}", "b{3, 4}"]\na=2 b=6 c=4\n6\n1 two true\ntwotwo\ntwotwo\n3\n5\n[1, 0, 6]\n6')" ] \
   && block_tuple_port; then
  echo "  compile_block_tuple: identical stdout ($(tr -d '\r' < "$WORK/out_cr_block_tuple.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_block_tuple diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped block_recursion "$REPO/bench/fixtures/compile_block_recursion" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_block_recursion.txt")" = "$(printf 'true\n2\ntrue\n50')" ] \
   && block_recursion_port; then
  echo "  compile_block_recursion: identical stdout ($(tr -d '\r' < "$WORK/out_cr_block_recursion.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_block_recursion diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped proc_result "$REPO/bench/fixtures/compile_proc_result" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_proc_result.txt")" = "$(printf 'dog\ndog\ndog\nproc\nnumber\nint 2\nnil\nresult 2\nno result\n[2, 3, 7, 5, 1, -1, 3, 9]')" ] \
   && proc_result_port; then
  echo "  compile_proc_result: identical stdout ($(tr -d '\r' < "$WORK/out_cr_proc_result.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_proc_result diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped union_free "$REPO/bench/fixtures/compile_union_free" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_union_free.txt")" = "$(printf '[1]\nnot a number: bad\nrefused\n(Int32 | String)\nArray(Int32 | Shop::Errors::Bad | Shop::Errors::Refused | String)\n(Char | Int32)\n(String | Nil)\nInt32\n(Int32 | String)\n1\n2')" ] \
   && union_free_port; then
  echo "  compile_union_free: identical stdout ($(tr -d '\r' < "$WORK/out_cr_union_free.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_union_free diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped module_generic "$REPO/bench/fixtures/compile_module_generic" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_module_generic.txt")" = "$(printf '[true, false, true, true, true]\n[true, false, false, false, true]\n[false, false, false, true, false]\n[false, false, true, true, false]\n["capped 1", "other", "shelf 2", "shelf 0", "capped 0"]\n3\ncat\nanimal\nstone\n0')" ] \
   && module_generic_port; then
  echo "  compile_module_generic: identical stdout ($(tr -d '\r' < "$WORK/out_cr_module_generic.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_module_generic diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped field_unions "$REPO/bench/fixtures/compile_field_unions" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_field_unions.txt")" = "$(printf 'name: String\nString\nport: Int32\nInt32\nhost: Nil, String\nString\nlist: Array(String)\nArray(String)\npair: Int32, String, Nil\nInt32\nShape / Nil false\nNil / Dot true\nNil / Proc(Int32, Int32) true\nTuple(Int32, String) / Nil false\n["z", "at", "lists"]\n["x", "y", "z"]\n["x", "y"]\nz false 0 Int32 false\nat false 0 Point false\nlists true 2 Hash true')" ] \
   && field_unions_port; then
  echo "  compile_field_unions: identical stdout ($(tr -d '\r' < "$WORK/out_cr_field_unions.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_field_unions diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped block_splat "$REPO/bench/fixtures/compile_block_splat" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_block_splat.txt")" = "$(printf '{1, "two", 3.5}\n1\n{"two", 3.5}\n{1, "two"}\n3.5\n1\n{"two"}\n3.5\n1\ntwo\n3.5\n{}\n1\n3\ntwo\nTuple(String, Float64)\n{ {1, "x"} }\n{ {1, "x"}, 0 }\nxx\n1\n9\n{1, '\''c'\'', nil}\n1\nx\nz\n0\n{1, "x", '\''z'\''}\n{1, "a"}\nTuple(Int32 | String, Int32 | String)\n{"b", 2}\nTuple(Int32 | String, Int32 | String)\ntwo')" ] \
   && block_splat_port; then
  echo "  compile_block_splat: identical stdout ($(tr -d '\r' < "$WORK/out_cr_block_splat.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_block_splat diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped initializer_blocks "$REPO/bench/fixtures/compile_initializer_blocks" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_initializer_blocks.txt")" = "$(printf '3\n6\nsum 40\neven 2\nover 3\n11\n16\n5\n4\ntrue\nfalse')" ] \
   && initializer_blocks_port; then
  echo "  compile_initializer_blocks: identical stdout ($(tr -d '\r' < "$WORK/out_cr_initializer_blocks.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_initializer_blocks diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped unit_reach "$REPO/bench/fixtures/compile_unit_reach" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_unit_reach.txt")" = "$(printf '6')" ] \
   && unit_reach_port; then
  echo "  compile_unit_reach: identical stdout ($(tr -d '\r' < "$WORK/out_cr_unit_reach.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_unit_reach diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped abstract_arguments "$REPO/bench/fixtures/compile_abstract_arguments" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_abstract_arguments.txt")" = "$(printf 'a=1 b=2.5 c=x 3\n1.5 nil\ns 3\n1.5 2\n3\n2\n4\ns\nnone\n3\nRight\n1\n2.5\n\nnone\n3\n4.0\n1\n2.5\n{3, 4}\n1\n2.5\n{3.5, 4}')" ] \
   && abstract_arguments_port; then
  echo "  compile_abstract_arguments: identical stdout ($(tr -d '\r' < "$WORK/out_cr_abstract_arguments.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_abstract_arguments diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped alias_uses "$REPO/bench/fixtures/compile_alias_uses" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_alias_uses.txt")" = "$(printf '56\nStd::Slice::Slice(UInt8) Array(String) Node Std::Slice::Slice(UInt8)\ntrue\n2\ntrue\n0\ntrue\n1')" ] \
   && alias_uses_port; then
  echo "  compile_alias_uses: identical stdout ($(tr -d '\r' < "$WORK/out_cr_alias_uses.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_alias_uses diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped initialize_default "$REPO/bench/fixtures/compile_initialize_default" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_initialize_default.txt")" = "$(printf '20 3 6')" ] \
   && initialize_default_port; then
  echo "  compile_initialize_default: identical stdout ($(tr -d '\r' < "$WORK/out_cr_initialize_default.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_initialize_default diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped bit_intrinsics "$REPO/bench/fixtures/compile_bit_intrinsics" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_bit_intrinsics.txt")" = "$(printf '64 64 0 0 0\n0 63 1 72057594037927936 2\n63 0 1 128 0\n0 7 32 17279655951921914625 163971058432973790\n0 0 64 18446744073709551615 18446744073709551614\n40 23 1 65536 2199023255552\n32 32 0 0 0 3\n0 31 1 16777216 1 2147483651\n31 0 1 128 2147483648 3\n0 7 12 1732584193 19088743 2147483651\n0 0 32 4294967295 4294967295 2147483651\n16 15 1 256 65536 3\n16 16 0 0\n0 15 1 256\n15 0 1 128\n0 7 4 8961\n0 0 16 65535\n8 8 0 64\n0 7 1 192\n7 0 1 64\n0 2 3 192\n0 0 8 192\n4411739960089563238')" ] \
   && bit_intrinsics_port; then
  echo "  compile_bit_intrinsics: identical stdout ($(tr -d '\r' < "$WORK/out_cr_bit_intrinsics.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_bit_intrinsics diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped block_leaves_subclass "$REPO/bench/fixtures/compile_block_leaves_subclass" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_block_leaves_subclass.txt")" = "$(printf '3\nShape\nShape\n4\nSquare\nShape\n3\n5\n3\n4\n5\n3\n3\n4\n3\n4\nbox\nint box\nint box\n4')" ] \
   && block_leaves_subclass_port; then
  echo "  compile_block_leaves_subclass: identical stdout ($(tr -d '\r' < "$WORK/out_cr_block_leaves_subclass.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_block_leaves_subclass diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if refusal_shipped alias_union_refused "$REPO/bench/fixtures/compile_alias_union_refused" main.iyi prelude \
   && refusal_shipped alias_argument_refused "$REPO/bench/fixtures/compile_alias_argument_refused" main.iyi prelude \
   && alias_unstored_port; then
  echo "  compile_alias_union_refused, compile_alias_argument_refused: refused as hosted refuses them"
else
  echo "  FAIL: compile_alias_union_refused / compile_alias_argument_refused: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped alias_array_size "$REPO/bench/fixtures/compile_alias_array_size" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_alias_array_size.txt")" = "$(printf 'three\nfour\nthrees\nfours\nthree or text\nthree or text\nnine')" ] \
   && refusal_shipped alias_array_size_refused "$REPO/bench/fixtures/compile_alias_array_size_refused" main.iyi prelude \
   && alias_array_size_port; then
  echo "  compile_alias_array_size: identical stdout ($(tr -d '\r' < "$WORK/out_cr_alias_array_size.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_alias_array_size diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped tuple_hierarchy "$REPO/bench/fixtures/compile_tuple_hierarchy" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_tuple_hierarchy.txt")" = "$(printf '3\n3\n3\n4\n4\n4\nTuple(Shape, Int32)\n3\n4\nshape\nsquare\n3\n4\n4\n4\n(Array(Tuple(Shape, Int32)) | Array(Tuple(Shape, Int32)))\n3\n3\n4\n4\n3\n4\n3\n4\n4\n4\n3\n4\n4\n[{other, 1}]\nfalse\nnamed\nfalse\nnil\nother\nfalse\nother\nnamed\nother\n2\n3\nfalse\n2\n3\nfalse\n2\ntrue\n0\n1\ntrue\n2\n1\nfalse\n2\nfalse\n1')" ] \
   && tuple_hierarchy_port; then
  echo "  compile_tuple_hierarchy: identical stdout ($(tr -d '\r' < "$WORK/out_cr_tuple_hierarchy.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_tuple_hierarchy diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped union_class_and_chain_order "$REPO/bench/fixtures/compile_union_class_and_chain_order" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_union_class_and_chain_order.txt")" = "$(printf 'false\nfalse\nfalse\nneither Twig\ntrue\nstem\nstem\nleaf\nsprig\nnone\nlooped')" ] \
   && union_class_and_chain_order_port; then
  echo "  compile_union_class_and_chain_order: identical stdout ($(tr -d '\r' < "$WORK/out_cr_union_class_and_chain_order.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_union_class_and_chain_order diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped typeof_rows "$REPO/bench/fixtures/compile_typeof_rows" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_typeof_rows.txt")" = "$(printf 'Proc((Int32 | Nil))\n2\n(Proc((Int32 | Nil)) | Proc(Nil))\n(Proc((Int32 | Nil)) | Proc(Nil))\n(Proc((Int32 | Nil)) | Proc(Nil) | Nil)\n(Proc((Int32 | Nil)) | Proc(Nil))\nProc((Int32 | Nil))\nSub(Char)\nother\nother\nLeaf(Char)\npanicked\nWide(Char)')" ] \
   && typeof_rows_port; then
  echo "  compile_typeof_rows: identical stdout ($(tr -d '\r' < "$WORK/out_cr_typeof_rows.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_typeof_rows diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped imported_class_var "$REPO/bench/fixtures/compile_imported_class_var" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_imported_class_var.txt")" = "$(printf '3\n4\n4\n1\n2\ntrue\n[1, 2]\n6\n3 4 1')" ] \
   && imported_class_var_port; then
  echo "  compile_imported_class_var: identical stdout ($(tr -d '\r' < "$WORK/out_cr_imported_class_var.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_imported_class_var diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped lib_intrinsics "$REPO/bench/fixtures/compile_lib_intrinsics" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_lib_intrinsics.txt")" = "$(printf '1024.0\n0.125\n1.0\n10.0\n-1.0\n2.0\n-0.0\n0.0\nfalse\nfalse\n4611967493404098560\n2\n55\n70\n128\n128\n2147483648\n510274632\n9223372036854775808\n17848844570815808640\n7\n-2147483648\n3\n-7\n4000000000\n3\n2147483647\n-2147483648\n4\n255\n-32768\n0\n{-2147483648, true}\n{4, false}\n{0, true}\n{9, false}\n{127, true}\n{2, false}\n7\n-7\n2\n4\n-2\n0\n2\n72623859790382856\n72340172838076673')" ] \
   && lib_intrinsics_port; then
  echo "  compile_lib_intrinsics: identical stdout ($(tr -d '\r' < "$WORK/out_cr_lib_intrinsics.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_lib_intrinsics diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped processor_intrinsics "$REPO/bench/fixtures/compile_processor_intrinsics" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_processor_intrinsics.txt")" = "$(printf '1000\ntrue\n42\ntrue\ntrue\n1')" ] \
   && processor_intrinsics_port && debugtrap_port; then
  echo "  compile_processor_intrinsics: identical stdout ($(tr -d '\r' < "$WORK/out_cr_processor_intrinsics.txt" | tr '\n' ' ')), debugtrap ends as the shipped build"
else
  echo "  FAIL: compile_processor_intrinsics diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped intrinsic_dead "$REPO/bench/fixtures/compile_intrinsic_dead" main.iyi \
   && intrinsic_dead_port && intrinsic_refused_port; then
  echo "  compile_intrinsic_refused: a name that is not lowered is refused where it can be called"
else
  echo "  FAIL: compile_intrinsic_refused: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped c_conversion "$REPO/bench/fixtures/compile_c_conversion" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_c_conversion.txt")" = "$(printf '0\n2\n3\n4\n2\n5\n6\n4\n8\n11\n0\n14\n-4\n-3\n-5\nString\n0\nfalse\n21\n22\n0')" ] \
   && c_conversion_port; then
  echo "  compile_c_conversion: identical stdout ($(tr -d '\r' < "$WORK/out_cr_c_conversion.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_c_conversion diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped measured_arguments "$REPO/bench/fixtures/compile_measured_arguments" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_measured_arguments.txt")" = "$(printf 'StaticArray(UInt8, 24)\nStaticArray(UInt8, 12)\nStaticArray(UInt8, 16)\nStaticArray(UInt8, 16)\nStaticArray(UInt8, 16)\ntrue\ntrue\n16')" ] \
   && refusal_shipped measured_grown "$REPO/bench/fixtures/compile_measured_grown_refused" main.iyi prelude \
   && refusal_shipped measured_declared "$REPO/bench/fixtures/compile_measured_declared_refused" main.iyi prelude \
   && measured_arguments_port; then
  echo "  compile_measured_arguments: identical stdout ($(tr -d '\r' < "$WORK/out_cr_measured_arguments.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_measured_arguments diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped alias_parents "$REPO/bench/fixtures/compile_alias_parents" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_alias_parents.txt")" = "$(printf '[7, 7]\n["w!", "w!"]\nheld\n9\ntrue\ntrue\nthree\nfour\ntwo\nmany\nints\nclass\nboth')" ] \
   && alias_parents_port; then
  echo "  compile_alias_parents: identical stdout ($(tr -d '\r' < "$WORK/out_cr_alias_parents.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_alias_parents diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped nested_finished "$REPO/bench/fixtures/compile_nested_finished" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_nested_finished.txt")" = "$(printf 'Red Blue\n16')" ] \
   && nested_finished_port; then
  echo "  compile_nested_finished: identical stdout ($(tr -d '\r' < "$WORK/out_cr_nested_finished.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_nested_finished diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped c_struct_other_lib "$REPO/bench/fixtures/compile_c_struct_other_lib" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_c_struct_other_lib.txt")" = "$(printf '5000000000\nTwo\n4\nInt8\nLibBase::Handle\nStaticArray(UInt8, 4)\nPointer(LibBase::Head)\nProc(Int64, Pointer(LibBase::Inner), Int32)\n56\n48\n64')" ] \
   && c_struct_other_lib_port; then
  echo "  compile_c_struct_other_lib: identical stdout ($(tr -d '\r' < "$WORK/out_cr_c_struct_other_lib.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_c_struct_other_lib diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped yield_scope_unread "$REPO/bench/fixtures/compile_yield_scope_unread" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_yield_scope_unread.txt")" = "$(printf '60\n1\n6')" ] \
   && yield_scope_unread_port; then
  echo "  compile_yield_scope_unread: identical stdout ($(tr -d '\r' < "$WORK/out_cr_yield_scope_unread.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_yield_scope_unread diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_type_links "$REPO/bench/fixtures/compile_macro_type_links" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_type_links.txt")" = "$(printf 'Base(Int32)\nBase(Array(String))\nInt32\nArray(String)\n0\n[Ints, More]\n[Texts]')" ] \
   && macro_type_links_port; then
  echo "  compile_macro_type_links: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_type_links.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_macro_type_links diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
printf '[5]\n["behind"]\n(Array(Int32) | Array(String))\n[7]\n["turn"]\n["turn"]\n[8]\n["loop"]\n[9]\n["next"]\n1\n["next"]\n2\n1\n2\n(Bool | Int32)\n1\n[1]\ntrue\n(Float64 | Nil)\nfalse\n(Float64 | Nil)\n[5]\n["return"]\n1\nnil\n(Int32 | Nil)\n7\n(Int32 | Nil)\ns\n(Bool | Char | Float64 | String)\ntrue\n(Bool | Char | Float64 | String)\n2.5\n(Bool | Char | Float64 | String)\nc\n(Bool | Char | Float64 | String)\nnil\n2\n11\n12\nown\n"abc"\n2\n11\n12\nown\nbye\n(Int32 | Nil)\ntrue\nnil\n(Int32 | Nil)\nfalse\n7\nbye\n(Int32 | Nil)\nfalse\n8\nbye\n(Int32 | Nil)\ntrue\nnil\nbye\nnil\n2\nbye\n"s"\n"a"\n2.5\n' > "$WORK/out_cr_defer_left.txt"
if defer_left_port; then
  echo "  compile_defer_left: what each cleanup left ($(tr -d '\r' < "$WORK/out_iyi_defer_left.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_defer_left diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
printf 'nil\nNil\nnil\nnil\n5\nInt32\n5\n5\n"s"\nString\n"s"\n"s"\nnil\n7\nnil\n1\n7\nnil\nnone\nnil\ntrue\nfalse\n4\n0\n6\n0\nnil\nnil\n' > "$WORK/out_cr_and_names.txt"
if and_names_port; then
  echo "  compile_and_names: nil stays nil ($(tr -d '\r' < "$WORK/out_iyi_and_names.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_and_names diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
printf '3\n4\n[3, 4]\n[3, 4]\n[3, 4]\n3\n4\n3\n4\ntrue\n3\n4\n4\n3\n4\n4\n3\n13\n4\n14\n4\n3\n13\n3\n2\nsquare\n4\n4\nfalse\n4\n33\n3\n33\n44\n4\n44\n3\n4\n13\n24\n4\n3\n5\n3\n4\n3\n4\n' > "$WORK/out_cr_pointer_hierarchy.txt"
if pointer_hierarchy_port; then
  echo "  compile_pointer_hierarchy: what is written through a pointer is read ($(tr -d '\r' < "$WORK/out_iyi_pointer_hierarchy.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_pointer_hierarchy diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
printf '%s\n' 'a Square is given to a tuple made with a Shape, which holds no class below it: make the tuple with `.as(Shape)` behind that object, or write the type of what holds it, as in `[] of Tuple(Shape, Int32)`' > "$WORK/msg_cr_tuple_class_refused.txt"
if tuple_class_refused_port; then
  echo "  compile_tuple_class_refused: $(cat "$WORK/msg_cr_tuple_class_refused.txt")"
else
  echo "  FAIL: compile_tuple_class_refused: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped spawn_folded_loop "$REPO/bench/fixtures/compile_spawn_folded_loop" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_spawn_folded_loop.txt")" = "$(printf 'a\n5\n6\n6\n5\n5\n1\n5\nshape\nsquare\nsquare')" ] \
   && spawn_folded_loop_port; then
  echo "  compile_spawn_folded_loop: identical stdout ($(tr -d '\r' < "$WORK/out_cr_spawn_folded_loop.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_spawn_folded_loop diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped spawn_proc_call "$REPO/bench/fixtures/compile_spawn_proc_call" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_spawn_proc_call.txt")" = "$(printf 'told 2\ntold 2\ntold 3\ntold 4')" ] \
   && spawn_proc_call_port; then
  echo "  compile_spawn_proc_call: identical stdout ($(tr -d '\r' < "$WORK/out_cr_spawn_proc_call.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_spawn_proc_call diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped proc_literal_module "$REPO/bench/fixtures/compile_proc_literal_module" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_proc_literal_module.txt")" = "$(printf 'told\ntwo\n5\n[6, [7]]\n5\ns')" ] \
   && proc_literal_module_port; then
  echo "  compile_proc_literal_module: identical stdout ($(tr -d '\r' < "$WORK/out_cr_proc_literal_module.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_proc_literal_module diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped new_double_splat "$REPO/bench/fixtures/compile_new_double_splat" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_new_double_splat.txt")" = "$(printf 'a 1 NamedTuple()\nlist 1\nlist 2\nlist 0\na 1 NamedTuple(z: Int32)\na 1 NamedTuple(z: Int32)\na 1 NamedTuple()\nlist 1\nlist 2\nlist 0\na 1 NamedTuple(z: Int32)\npair 1 1 NamedTuple()\nmore 1 0\nmore 1 1\nmore 1 2\npair 1 5 NamedTuple(z: Int32)\na 1 NamedTuple()\nlist 2\na 1 NamedTuple(z: String)\na 1 NamedTuple()\nlist 1')" ] \
   && new_double_splat_port; then
  echo "  compile_new_double_splat: identical stdout ($(tr -d '\r' < "$WORK/out_cr_new_double_splat.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_new_double_splat diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped import_beside_own "$REPO/bench/fixtures/compile_import_beside_own" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_import_beside_own.txt")" = "$(printf 'own s\nbase 3\nblock 5\nclass 1.5, base 6, own s, base true 1\nbase 5\nbase 1\nbase 9')" ] \
   && import_beside_own_port; then
  echo "  compile_import_beside_own: identical stdout ($(tr -d '\r' < "$WORK/out_cr_import_beside_own.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_import_beside_own diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped closure_unassigned "$REPO/bench/fixtures/compile_closure_unassigned" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_closure_unassigned.txt")" = "$(printf 'nil\ns\n"s"\n5\n5\ns\n5\n5\n5\n(Int32 | Nil)\n5\n(Int32 | Nil)\n5\n1\n(Int32 | Nil)\n1\n(Int32 | Nil)\n1\n5\n(Int32 | Nil)\n5\n1\n(Int32 | Nil)\n1\nnil\nnil\n"a"\n5\n"a"\n"a"\n5')" ] \
   && closure_unassigned_port; then
  echo "  compile_closure_unassigned: identical stdout ($(tr -d '\r' < "$WORK/out_cr_closure_unassigned.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_closure_unassigned diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped bound_arguments "$REPO/bench/fixtures/compile_bound_arguments" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_bound_arguments.txt")" = "$(printf '4\n4\n4\n4\n3\n4\n4')" ] \
   && bound_arguments_port; then
  echo "  compile_bound_arguments: identical stdout ($(tr -d '\r' < "$WORK/out_cr_bound_arguments.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_bound_arguments diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped block_alias_output "$REPO/bench/fixtures/compile_block_alias_output" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_block_alias_output.txt")" = "$(printf '3\n4\n4\n4\n4\n44\n34\n44\n4\n34')" ] \
   && block_alias_output_port; then
  echo "  compile_block_alias_output: identical stdout ($(tr -d '\r' < "$WORK/out_cr_block_alias_output.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_block_alias_output diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped include_names "$REPO/bench/fixtures/compile_include_names" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_include_names.txt")" = "$(printf 'Table::Row\nArray(Table::Row)\nProc(Table::Row, Node)\nTuple(Table::Row, Node | Nil)\nInt32\nHash(Int32, Kept::Row)\nArray(Int16)\nTuple(Late, Array(Late))\nArray(Late)\nHash(Tree::Kind, Tree::Node)\n(Array(Tree::Node) | Row)\nArray(Lent::Row)\nArray(Lent::Row | Nil)\nArray(Late)\nTuple(Late, Int32)\nLate\nTuple(Late, Int32)\n(Late | Nil)\nLate\none Late\nother Tuple(One::Late, Int8)\none (One::Late | Nil)\none Int8\none Int8\n(Array(Early::Coming) | Nil) (Tuple(Early::Coming, Int32) | Nil)')" ] \
   && include_names_port; then
  echo "  compile_include_names: identical stdout ($(tr -d '\r' < "$WORK/out_cr_include_names.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_include_names diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped include_paths "$REPO/bench/fixtures/compile_include_paths" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_include_paths.txt")" = "$(printf 'two, one, root\nz\nz\na\nm z q a late own \nchild, mid, zed\n0\n8\n10\n32\n40\nz\na\na late z last \nz\na\na late held z box \nMain::Mid\nMain::Zed\nMain::Aaa\nMain::Base\nMain::Mid\nMain::Zed\nReference\nObject\n-- lower\ndeep\ndeep\ndeep\ndeep \n-- grown\ndeep\ndeep \n-- twice\ndeep\ndeep ')" ] \
   && include_paths_port; then
  echo "  compile_include_paths: identical stdout ($(tr -d '\r' < "$WORK/out_cr_include_paths.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_include_paths diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped class_var_holder "$REPO/bench/fixtures/compile_class_var_holder" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_class_var_holder.txt")" = "$(printf '8\n8\n9\ntrue\n9\n9\n10\n9\n2\nMain::Base 103 Main::Base3 3\nMain::Base 103 Main::Base3 7\n12')" ] \
   && class_var_holder_port; then
  echo "  compile_class_var_holder: identical stdout ($(tr -d '\r' < "$WORK/out_cr_class_var_holder.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_class_var_holder diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped generic_module_methods "$REPO/bench/fixtures/compile_generic_module_methods" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_generic_module_methods.txt")" = "$(printf 'lifted low\nlifted lowlifted low 2\nlifted low\nlifted lowlifted low 5\nlifted low s\nlifted lowlifted low 9\nInt8 lifted low\nlifted lowlifted low 2\nlifted low\n5\n5\nlifted low\nLifted(T)\nClass')" ] \
   && generic_module_methods_port; then
  echo "  compile_generic_module_methods: identical stdout ($(tr -d '\r' < "$WORK/out_cr_generic_module_methods.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_generic_module_methods diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped generic_macros "$REPO/bench/fixtures/compile_generic_macros" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_generic_macros.txt")" = "$(printf 'up\nup\n4\nup\n1\n2\nupup{"a", "b", String}\nup\n5\nup{"c", Int8}\nup\nhides\nhides\nup\n2\n8')" ] \
   && generic_macros_port; then
  echo "  compile_generic_macros: identical stdout ($(tr -d '\r' < "$WORK/out_cr_generic_macros.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_generic_macros diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_bound_names "$REPO/bench/fixtures/compile_macro_bound_names" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_bound_names.txt")" = "$(printf '(Int64 | Nil) (Int32 | Int64) Array(Int64 | Nil)\nInt64\npair\nlow\nother\nInt64, String\nTuple(String | Nil, Int8)\nTuple(Lower | Nil, Int8)\nHash(Int8, Int32 | Nil) Proc(Int8, (Int32 | Nil)) NamedTuple(a: Int8, b: Int32 | Nil)\n(Hidden | Nil) (Hidden | Int32) Array(Hidden | Nil)\nNil, Low\nMost(Int16) Deep(Int16, Int32) Plain Has(Int32) Has(Array(Int16)) Up(Int8) Most(Int8) Deep(Int8, Int32) Plain Has(Int32) Has(Array(Int8)) Reference Object\n4\n(Lower | Lowest) Lower, Lowest Array(Low) (Lower | Lowest)\n(Int8 | Low) Int8, Low Array(Int8 | Low) (Lower | Lowest)\ntrue\nfalse\nInt32, Low, String\nLow')" ] \
   && macro_bound_names_port; then
  echo "  compile_macro_bound_names: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_bound_names.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_macro_bound_names diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_import_scope "$REPO/bench/fixtures/compile_macro_import_scope" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_import_scope.txt")" = "$(printf 'def 9\nmacro 1\nother macro 2\ndef 3\ndef 4\ndef 5\ndef 8\ndef 6\ndef 7\nmacro 10\nmacro 11\nown 1\nmacro 12\nmacro 13\ndef 14\nshouted 15\nshouted 16')" ] \
   && macro_import_scope_port; then
  echo "  compile_macro_import_scope: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_import_scope.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_macro_import_scope diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped constant_and_parameter "$REPO/bench/fixtures/compile_constant_and_parameter" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_constant_and_parameter.txt")" = "$(printf '["s1"]\n["a1"]\n["1", "2"]\nString Int32\nHash(Int8, Array(Int8))\n6\nArray(Char) Float64\n7 5\n3\nStaticArray(Int8, 4) Int32')" ] \
   && constant_and_parameter_port; then
  echo "  compile_constant_and_parameter: identical stdout ($(tr -d '\r' < "$WORK/out_cr_constant_and_parameter.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_constant_and_parameter diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped class_objects "$REPO/bench/fixtures/compile_class_objects" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_class_objects.txt")" = "$(printf 'true\ntrue\nup\ntrue\nfalse\nfalse\nnone\ntrue\ntrue\nfalse\nonly\ntrue\ntrue\nfalse\nonly\nkept 4\nkept 5\nkept Int32 6 1\ntrue\nkept Int32 7 3\nkept 8\nlow 4 m\nlow 5 m\nlow Int32 6 2\ntrue\nlow Int32 7 3\nlow 8 m\nown [4, 4]\nown [5, 5]\nkept Int32 6 1\ntrue\nkept Int32 7 3\nown [8, 8]\nown [4, 4]\nown [5, 5]\nkept Int32 6 1\ntrue\nkept Int32 7 3\nown [8, 8]\nfar [4]\nfar [5]\nlow Int32 6 2\ntrue\nlow Int32 7 3\nfar [8]\nlow Int32 9 2\nown [9, 9]\n0\n0\nfalse\n4\n4\ntrue\nraw 3\nraw 3\nlow 3 5\nlow 3 5')" ] \
   && class_objects_port; then
  echo "  compile_class_objects: identical stdout ($(tr -d '\r' < "$WORK/out_cr_class_objects.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_class_objects diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped body_statements "$REPO/bench/fixtures/compile_body_statements" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_body_statements.txt")" = "$(printf 'aa 1 App::Aa\nlent 2 App::Aa\nApp::Aa\naa 3 App::Aa\naa 1 App::Aa\nA 1 A\nA s s\nA 1 A\nA 2 A\nA 3 A\nA 4 A\nA 4 A\nA 7 A\nA 5 A\nA\nA 6 A\nIn 1\nA 1 B\nA 1 B\nG 1\nLent 1 M\nS 1\nA 9 A\nUser new\ntrue\nPost new\nfalse\n[]\n["User users", "User name"]\n["Post posts"]\nmain 1\nmain 1\nmain'\''s')" ] \
   && body_statements_port; then
  echo "  compile_body_statements: identical stdout ($(tr -d '\r' < "$WORK/out_cr_body_statements.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_body_statements diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped unset_locals "$REPO/bench/fixtures/compile_unset_locals" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_unset_locals.txt")" = "$(printf 'nil\n1 nil\n2 nil\nnil\nnil\nnil\nnil\nnil\nnil\nnil\nset\nnil\nnil\nnil\n8\nkept\ngo')" ] \
   && unset_locals_port; then
  echo "  compile_unset_locals: identical stdout ($(tr -d '\r' < "$WORK/out_cr_unset_locals.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_unset_locals diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
printf 'nil\n6\nnil\n8\n6\nnil\n"marked"\n7\n11 ["none", "left"]\n12 ["none", "left", "right"]\n11 ["none", "up"]\n11 ["none", "tally"]\n' > "$WORK/out_cr_trait_class_variables.txt"
if trait_class_variables_port; then
  echo "  compile_trait_class_variables: $(tr '\n' ' ' < "$WORK/out_cr_trait_class_variables.txt")"
else
  echo "  FAIL: compile_trait_class_variables diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
echo asked > "$WORK/out_cr_untyped_asked.txt"
if prelude_shipped cast_in_closure "$REPO/bench/fixtures/compile_cast_in_closure" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_cast_in_closure.txt")" = "$(printf '"t"\n1\nproc\nblock\n3\n4\nprogram')" ] \
   && cast_in_closure_port; then
  echo "  compile_cast_in_closure: identical stdout ($(tr -d '\r' < "$WORK/out_cr_cast_in_closure.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_cast_in_closure diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped generic_superclass "$REPO/bench/fixtures/compile_generic_superclass" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_generic_superclass.txt")" = "$(printf 'plate Int32\nInt32\ntrue\nplate String\nString\nfalse\ncup Int32\nArray(Int32)\nfalse\na dish\na pot\na box')" ] \
   && generic_superclass_port; then
  echo "  compile_generic_superclass: identical stdout ($(tr -d '\r' < "$WORK/out_cr_generic_superclass.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_generic_superclass diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped untyped_code "$REPO/bench/fixtures/compile_untyped_code" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_untyped_code.txt")" = "$(printf 'loops\ntext\n101\n3\nInt32\n(Int32 | String)\n1\n(Int32 | String)\ns\n(Int32 | String)\n1\n3\nabc\n1\n1\nsxx\n1\nString')" ] \
   && untyped_code_port; then
  echo "  compile_untyped_code: identical stdout ($(tr -d '\r' < "$WORK/out_cr_untyped_code.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_untyped_code diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped body_order "$REPO/bench/fixtures/compile_body_order" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_body_order.txt")" = "$(printf '1 program\n2 one\n3 if\n4 suffix\n5 unless\n6 while\n7 while\n8 until\n9 case\n10 and\n11 or\n12 local 11\n13 written 12\n14 both 15\n15 typed 14\n16 late 15\n17 ternary\n18 begin\n19 block\n20 proc 19\n21 text\n22 array\n23 variable 22\n24 constant 23\n25 macro 24\n26 nested\n27 nested if\n28 last\n29 between\n30 again\n31 reopened\n32 struct\n33 struct'\''s 32\n34 generic\n35 generic if\n36 module\n37 module if\n38 in a module\n39 in a module 38\n40 end')" ] \
   && body_order_port; then
  echo "  compile_body_order: identical stdout ($(tr -d '\r' < "$WORK/out_cr_body_order.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_body_order diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped body_traits "$REPO/bench/fixtures/compile_body_traits" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_body_traits.txt")" = "$(printf 'program\nTag 1\nTag 2\nTag 3\nTag 4\nTag 5\nTag 1\nTag text q\nif\nTag 1\ngen 1\nIn 1\nin\nB 2\nimpl\nA 1\nA\nimpl'\''s if\nB 1\na\nb\naround\nin around\nbehind')" ] \
   && body_traits_port; then
  echo "  compile_body_traits: identical stdout ($(tr -d '\r' < "$WORK/out_cr_body_traits.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_body_traits diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped free_beside_number "$REPO/bench/fixtures/compile_free_beside_number" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_free_beside_number.txt")" = "$(printf '1.0\n1.5\nnil\n1 1.0 2.0\ns 3.0 1.0\nc nil 1.0\nfloat 1.0\nother "s"\nother true\nfloat 2.5\nArray(Int32)\nFloat64\n1 Int32\n1.5 Float64\n"s" String\n4 Int32\nFloat32 3 Int64\nFloat32 6 Int64\nFloat32 "x" String')" ] \
   && free_beside_number_port; then
  echo "  compile_free_beside_number: identical stdout ($(tr -d '\r' < "$WORK/out_cr_free_beside_number.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_free_beside_number diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped unsafe_tuples "$REPO/bench/fixtures/compile_unsafe_tuples" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_unsafe_tuples.txt")" = "$(printf '5\n5\n0\n1\n5\n2\na 5\nb 5\n{:a, :b}\n[1]')" ] \
   && unsafe_tuples_port; then
  echo "  compile_unsafe_tuples: identical stdout ($(tr -d '\r' < "$WORK/out_cr_unsafe_tuples.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_unsafe_tuples diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
printf '2999999993 Int64\n2999999991 Int64\n-21000000000 Int64\n-428571428 Int64\n4 Int64\n-428571428.5714286 Float64\n2999999993 Int64\n-1000000000 Int64\n-21000000000 Int64\n3000000000 Int64\n-7 Int32\n1555789312 Int64\n4000000009 UInt32\n2700 UInt16\n-63 Int64\n3000000005 Int64\n428571428 Int64\n12 Int64\n3000000049 Int64\n2999999993 Int64\n6 Int64\n3000000009 (Int32 | Int64)\n2999999993 Int64\n2999999993 Int64\n116444736000000000 UInt64\n3990000000 UInt32\n2 Int32\n3999999993 UInt32\n11654473600 (UInt32 | UInt64)\n' > "$WORK/out_cr_integer_operands.txt"
if integer_operands_port; then
  echo "  compile_integer_operands: $(tr '\n' ' ' < "$WORK/out_cr_integer_operands.txt")"
else
  echo "  FAIL: compile_integer_operands diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
printf 'Int8 Int16 89710509470320405\nInt8 Int32 89710509470320405\nInt8 Int64 89710509470320405\nInt8 Int128 89710509470320405\nInt8 UInt8 2005669729994794145\nInt8 UInt16 11258202544242781709\nInt8 UInt32 11258202544242781709\nInt8 UInt64 11258202544242781709\nInt8 UInt128 11258202544242781709\nInt16 Int8 14650456996931656176\nInt16 Int32 89710509470320405\nInt16 Int64 89710509470320405\nInt16 Int128 89710509470320405\nInt16 UInt8 16582109268282252260\nInt16 UInt16 14905246088951787879\nInt16 UInt32 11258202544242781709\nInt16 UInt64 11258202544242781709\nInt16 UInt128 11258202544242781709\nInt32 Int8 13543838906583240621\nInt32 Int16 4080530630348566953\nInt32 Int64 89710509470320405\nInt32 Int128 89710509470320405\nInt32 UInt8 14302186751923873638\nInt32 UInt16 3218239881192498862\nInt32 UInt32 10358008583790660293\nInt32 UInt64 11258202544242781709\nInt32 UInt128 11258202544242781709\nInt64 Int8 14484903638020639134\nInt64 Int16 14332949185644806798\nInt64 Int32 3027616265038383302\nInt64 Int128 89710509470320405\nInt64 UInt8 13501330225776400957\nInt64 UInt16 18273773113503410384\nInt64 UInt32 5391243598559711346\nInt64 UInt64 8680670593722814458\nInt64 UInt128 11258202544242781709\nInt128 Int8 11644780937517573133\nInt128 Int16 201277668966807155\nInt128 Int32 16864357371073272149\nInt128 Int64 10628967509824390314\nInt128 UInt8 14903985973365715122\nInt128 UInt16 11538093278672462306\nInt128 UInt32 5249762874239077979\nInt128 UInt64 7814439635657088718\nInt128 UInt128 7595208036695106737\nUInt8 Int8 7234885550250638086\nUInt8 Int16 16412017632496215245\nUInt8 Int32 16412017632496215245\nUInt8 Int64 16412017632496215245\nUInt8 Int128 16412017632496215245\nUInt8 UInt16 9140853442999461808\nUInt8 UInt32 9140853442999461808\nUInt8 UInt64 9140853442999461808\nUInt8 UInt128 9140853442999461808\nUInt16 Int8 6542018387325147123\nUInt16 Int16 2933425476048467521\nUInt16 Int32 16412017632496215245\nUInt16 Int64 16412017632496215245\nUInt16 Int128 16412017632496215245\nUInt16 UInt8 11108516136531681304\nUInt16 UInt32 9140853442999461808\nUInt16 UInt64 9140853442999461808\nUInt16 UInt128 9140853442999461808\nUInt32 Int8 3303385745363806610\nUInt32 Int16 2584329912813555600\nUInt32 Int32 12780372990915496263\nUInt32 Int64 16412017632496215245\nUInt32 Int128 16412017632496215245\nUInt32 UInt8 17697181067197728754\nUInt32 UInt16 14711253880285718440\nUInt32 UInt64 9140853442999461808\nUInt32 UInt128 9140853442999461808\nUInt64 Int8 11574388372338157950\nUInt64 Int16 14223430782095517196\nUInt64 Int32 563425300653325620\nUInt64 Int64 10124705887116690685\nUInt64 Int128 16412017632496215245\nUInt64 UInt8 5613663805227258910\nUInt64 UInt16 4564750990078231410\nUInt64 UInt32 12592544049891170748\nUInt64 UInt128 9140853442999461808\nUInt128 Int8 2730739703727737734\nUInt128 Int16 3192538528512196428\nUInt128 Int32 3090351072586492476\nUInt128 Int64 9494364165412676632\nUInt128 Int128 1380037048928783831\nUInt128 UInt8 4369090780021553282\nUInt128 UInt16 13401565928570988172\nUInt128 UInt32 6865473364919269938\nUInt128 UInt64 17508373214142623445\n' > "$WORK/out_cr_integer_pairs.txt"
if integer_pairs_port && integer_overflow_port && integer_pairs_port --release; then
  echo "  compile_integer_pairs: $(wc -l < "$WORK/out_cr_integer_pairs.txt") pairs of integer types answer as 0.22.0"
else
  echo "  FAIL: compile_integer_pairs: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
for one in "${INTEGER_REFUSED[@]}"; do
  if ! refusal_shipped "integer_$one" "$REPO/bench/fixtures/compile_integer_operands_refused" "$one.iyi" prelude; then
    echo "  FAIL: compile_integer_operands_refused: the shipped compiler builds $one.iyi"
    status=1
  fi
done
if integer_refused_port; then
  echo "  compile_integer_operands_refused: ${INTEGER_REFUSED[*]} in the shipped compiler's words"
else
  echo "  FAIL: compile_integer_operands_refused: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped asm_align "$REPO/bench/fixtures/compile_asm_align" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_asm_align.txt")" = "$(printf '7\n5\n1\n12\n23\n34')" ] \
   && asm_align_port; then
  echo "  compile_asm_align: identical stdout ($(tr -d '\r' < "$WORK/out_cr_asm_align.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_asm_align diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped constant_in_its_value "$REPO/bench/fixtures/compile_constant_in_its_value" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_constant_in_its_value.txt")" = "$(printf '4 7 Array(Pointer(Pointer(Void)))\n4\n7\n7\n5\nArray(Int32 | Int64)\nKinder\n2\nArray(Kept)\n3\n3\n4\nProc(Int32, Nil)\nnil\nKeep(Nil)\nnil\nArray(Array(Int32 | String))\n[["text 1", "text 2"], ["text 2", "text 3"]]\nArray(String)\n["text 1", "text 2"]')" ] \
   && constant_in_its_value_port; then
  echo "  compile_constant_in_its_value: identical stdout ($(tr -d '\r' < "$WORK/out_cr_constant_in_its_value.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_constant_in_its_value diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped constant_through_a_def "$REPO/bench/fixtures/compile_constant_in_its_value" through.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_constant_through_a_def.txt")" = "$(printf '1\n2\n1\n1')" ] \
   && constant_through_a_def_port; then
  echo "  compile_constant_in_its_value/through: identical stdout ($(tr -d '\r' < "$WORK/out_cr_constant_through_a_def.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_constant_in_its_value/through diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped dead_super "$REPO/bench/fixtures/compile_dead_super" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_dead_super.txt")" = "$(printf 'false\ntrue\ntrue\nfalse\ntrue')" ] \
   && dead_super_port; then
  echo "  compile_dead_super: identical stdout ($(tr -d '\r' < "$WORK/out_cr_dead_super.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_dead_super diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
printf '(Int32 | String) "text"\n3\n' > "$WORK/out_cr_other_body_captured.txt"
printf '(Int32 | String) "text"\n(Int32 | String) "text"\n(Int32 | String) "text"\n3\n' > "$WORK/out_cr_first_value_captured.txt"
for body in other_body first_value; do
  if "${body}_captured_port"; then
    echo "  compile_${body}_captured: $(tr '\n' ' ' < "$WORK/out_cr_${body}_captured.txt")"
  else
    echo "  FAIL: compile_${body}_captured diverged: $(cat "$WORK/why" 2>/dev/null)"
    status=1
  fi
  rm -f "$WORK/why"
done
if prelude_shipped body_locals "$REPO/bench/fixtures/compile_body_locals" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_body_locals.txt")" = "$(printf 'Array(Int32) 2\nnone\n(Array(Int32) | String)\n1\nimplimpl\nnil\nnil\nuser\nnumber 1\ntext q')" ] \
   && body_locals_port; then
  echo "  compile_body_locals: identical stdout ($(tr -d '\r' < "$WORK/out_cr_body_locals.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_body_locals diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_unset_locals "$REPO/bench/fixtures/compile_macro_unset_locals" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_unset_locals.txt")" = "$(printf 'def 4\ndef nil\n"one"\nand "one"\nnil\nand nil\nprogram nil')" ] \
   && macro_unset_locals_port; then
  echo "  compile_macro_unset_locals: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_unset_locals.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_macro_unset_locals diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped class_functions "$REPO/bench/fixtures/compile_class_functions" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_class_functions.txt")" = "$(printf 'put 1\n2 3 4 8 8 4 105 own 6 2 40 40 6 [2, 3] 16 9 2 3 10\nApp::Counts 2 true\n10\ntrue\nhas Int32 1 lent 2 lent 3 App::Lent\nrow 2 40\nWide\n7')" ] \
   && class_functions_port; then
  echo "  compile_class_functions: identical stdout ($(tr -d '\r' < "$WORK/out_cr_class_functions.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_class_functions diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
printf 'loud base\n8\n[<2>]\nlow loud base\n10\nloud base\n8\nloud base\n6\nloud base\n4\ngenlow Int32 loud base\n16\nover Int32 any Array(Int32)\ntyped Array(Int32)\nover String Array(String)\nover Array(Int32) any Array(Array(Int32))\ntyped Array(Array(Int32))\nlow Int32 over Array(Int32) Array(Array(Int32))\nlast low Int32 over Array(Int32) Array(Array(Int32))\nover Array(Int32) any Array(Array(Int32))\nover String Int32\nown Int32 typed Array(Int32)\nown String typed Array(String)\ntaken Array(Int8)\nlow loud base\ngenlow Int32 loud base\n' > "$WORK/out_cr_extended_super.txt"
if extended_super_port; then
  echo "  compile_extended_super: what the program says ($(tr -d '\r' < "$WORK/out_iyi_extended_super.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_extended_super diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped class_object_hierarchy "$REPO/bench/fixtures/compile_class_object_hierarchy" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_class_object_hierarchy.txt")" = "$(printf 'Wide Int32\n4\nWide String\nWide Int8\nCell Int32\n4\nCell String\nnone\nCell String\nWide String\nWide String\nCell Int32\nCell Array(Int32)\n8\nWide Symbol\nnamed Array(Int32)\nany Array(Int32)\nmine Array(Int32)\nCell Int32\nnamed Int32\nmine Int32\nany Int32\nnamed Array(Int8)\nany Array(Int8)\n1')" ] \
   && class_object_hierarchy_port; then
  echo "  compile_class_object_hierarchy: identical stdout ($(tr -d '\r' < "$WORK/out_cr_class_object_hierarchy.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_class_object_hierarchy diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped class_object_facts "$REPO/bench/fixtures/compile_class_object_facts" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_class_object_facts.txt" | sed -n '4p;17,18p;20p')" = "$(printf 'Main::Saw < Main::Tool, 2 true\nArray(Int32 | Main::Tool) Array(Int32 | Main::Tool)\nTuple(Int32 | Main::Tool, Int32) Tuple(Int32 | Main::Tool, Int32)\nProc((Int32 | Main::Tool)) Proc((Int32 | Main::Tool))')" ] \
   && class_object_facts_port; then
  echo "  compile_class_object_facts: identical stdout ($(grep -c "" "$WORK/out_cr_class_object_facts.txt") lines)"
else
  echo "  FAIL: compile_class_object_facts diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped generic_field_values "$REPO/bench/fixtures/compile_generic_field_values" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_generic_field_values.txt" | head -n 1)" = "blue [3, 4] dark wide Int32 nil" ] && generic_field_values_port; then
  echo "  compile_generic_field_values: identical stdout ($(tr -d '\r' < "$WORK/out_cr_generic_field_values.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_generic_field_values diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_tuple_types "$REPO/bench/fixtures/compile_macro_tuple_types" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_tuple_types.txt" | head -n 1)" = "a:Int32@0i;b:String@1;c:Main::Pen@2;d:Array(Int32 | Main::Pen)@3;çay:Int32@4i;" ] && macro_tuple_types_port; then
  echo "  compile_macro_tuple_types: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_tuple_types.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_macro_tuple_types diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped block_last_turn "$REPO/bench/fixtures/compile_block_last_turn" main.iyi && block_last_turn_port; then
  echo "  compile_block_last_turn: identical stdout ($(grep -c "" "$WORK/out_cr_block_last_turn.txt") lines)"
else
  echo "  FAIL: compile_block_last_turn diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped block_kept_procs "$REPO/bench/fixtures/compile_block_kept_procs" main.iyi && block_kept_procs_port; then
  echo "  compile_block_kept_procs: identical stdout ($(grep -c "" "$WORK/out_cr_block_kept_procs.txt") lines)"
else
  echo "  FAIL: compile_block_kept_procs diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped kept_block_class "$REPO/bench/fixtures/compile_kept_block_class" main.iyi && kept_block_class_port; then
  echo "  compile_kept_block_class: identical stdout ($(grep -c "" "$WORK/out_cr_kept_block_class.txt") lines)"
else
  echo "  FAIL: compile_kept_block_class diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped symbol_member "$REPO/bench/fixtures/compile_symbol_member" main.iyi && symbol_member_port; then
  echo "  compile_symbol_member: identical stdout ($(grep -c "" "$WORK/out_cr_symbol_member.txt") lines)"
else
  echo "  FAIL: compile_symbol_member diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped kept_and_yielded "$REPO/bench/fixtures/compile_kept_and_yielded" main.iyi && kept_and_yielded_port; then
  echo "  compile_kept_and_yielded: identical stdout ($(grep -c "" "$WORK/out_cr_kept_and_yielded.txt") lines)"
else
  echo "  FAIL: compile_kept_and_yielded diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if kept_and_yielded_own_port; then
  echo "  compile_kept_and_yielded, jumps and closures: the language's answers ($(grep -c "" "$WORK/out_iyi_kept_and_yielded_own.txt") lines)"
else
  echo "  FAIL: compile_kept_and_yielded, jumps and closures, diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped struct_family "$REPO/bench/fixtures/compile_struct_family" main.iyi && struct_family_port; then
  echo "  compile_struct_family: identical stdout ($(grep -c "" "$WORK/out_cr_struct_family.txt") lines)"
else
  echo "  FAIL: compile_struct_family diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped super_union "$REPO/bench/fixtures/compile_super_union" main.iyi && super_union_port; then
  echo "  compile_super_union: identical stdout ($(grep -c "" "$WORK/out_cr_super_union.txt") lines)"
else
  echo "  FAIL: compile_super_union diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped block_leaves "$REPO/bench/fixtures/compile_block_leaves" main.iyi && block_leaves_port; then
  echo "  compile_block_leaves: identical stdout ($(tr -d '\r' < "$WORK/out_cr_block_leaves.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_block_leaves diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if refusal_shipped endless_blocks "$REPO/bench/fixtures/compile_endless_blocks" main.iyi prelude && endless_blocks_port; then
  echo "  compile_endless_blocks: $(cat "$WORK/msg_cr_endless_blocks.txt"), under both"
else
  echo "  FAIL: compile_endless_blocks: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped module_twice "$REPO/bench/fixtures/compile_module_twice" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_module_twice.txt")" = "$(printf 'Array(Int32)\nArray(String)\ntrue\nfalse\nfalse\n4\n8\n{5, "a"}\n{"s", 1}\n6\ns!\n7\ns?\nArray(Int32)\nArray(Int32)\nbelow Array(String)\ntrue\nArray(Int32)\nArray(Array(Int32))\nArray(Int32)\nArray(String)\nArray(Int32) true\nArray(String) false\nArray(Int32)\nArray(String)\nArray(Int32)\nArray(Symbol)\nArray(String)\nArray(Array(Int32))\nArray(Symbol)\nArray(Int32)\nArray(Symbol)\nArray(Array(Int32))\nArray(Array(Symbol))\nArray(Symbol)\nArray(Array(Array(Symbol)))\nSymbol\nArray(String)\nArray(Array(String))\nArray(Array(Array(String)))\nArray(Bool)\nBool\nInt32\nInt32\nString\nArray(Array(Int32))\nArray(String)')" ] \
   && module_twice_port; then
  echo "  compile_module_twice: identical stdout ($(tr -d '\r' < "$WORK/out_cr_module_twice.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_module_twice diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped float32_literal_wide "$REPO/bench/fixtures/compile_float32_literal_wide" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_float32_literal_wide.txt")" = "$(printf '0.10000000149011612\n-0.10000000149011612\n0.699999988079071\n16777216.0\n3.4028234663852886e+38\n0.1\n16777217.0\n1.0000001192092896\n0.0\n0.5\n0.30000001192092896\n0.1\n0.10000000149011612\n0.1\n0.10000000149011612\n0.10000000149011612\n1.1000000014901161\n0.1\n0.10000000149011612\n-1')" ] \
   && float32_literal_wide_port; then
  echo "  compile_float32_literal_wide: identical stdout ($(tr -d '\r' < "$WORK/out_cr_float32_literal_wide.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_float32_literal_wide diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped print_expression "$REPO/bench/fixtures/compile_print_expression" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_print_expression.txt")" = "$(printf '1\n[3]\n[3, 3]\n[4, 4]\ntrue\ncase x\nwhen 1, 2\n  foo\nwhen Int32\n  a = 1\nelse\n  3\nend\ncase y\nin Int32\n  3\nin String\n  4\nend\nselect\nwhen a = ch.receive\n  b\nelse\n  d\nend\nwhile x\n  a = a + 1\nend\n\nx.nil?\nx.responds_to?(:foo)\na = b || (\n  3\n)\nx && (return 3)\nx ? (return) : 3')" ] \
   && print_expression_port; then
  echo "  compile_print_expression: identical stdout ($(tr -d '\r' < "$WORK/out_cr_print_expression.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_print_expression diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_written_types "$REPO/bench/fixtures/compile_macro_written_types" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_written_types.txt")" = "$(printf 'Int32 false false false false 1 false\nnilable String of [Nil, String]\nArray(String) false true false false 1 false\nnilable Float64 of [Float64, Nil]\nnilable Array(String) of [Nil, Array(String)]\nnilable Money of [Money, Nil]\n(Int32 | String) true false false false 2 false\nTuple(Int32, String) false false true false 1 false\nHash(String, Int32) false true false false 1 false')" ] \
   && macro_written_types_port; then
  echo "  compile_macro_written_types: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_written_types.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_macro_written_types diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped import_reach "$REPO/bench/fixtures/compile_import_reach" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_import_reach.txt")" = "$(printf 'front\n15')" ] \
   && import_reach_port; then
  echo "  compile_import_reach: identical stdout ($(tr -d '\r' < "$WORK/out_cr_import_reach.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_import_reach diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped derive_reads_defs "$REPO/bench/fixtures/compile_derive_reads_defs" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_derive_reads_defs.txt")" = "$(printf 'early seen\nlate missing\n"no association a"\n3')" ] \
   && derive_reads_defs_port; then
  echo "  compile_derive_reads_defs: identical stdout ($(tr -d '\r' < "$WORK/out_cr_derive_reads_defs.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_derive_reads_defs diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped leaf_assign "$REPO/bench/fixtures/compile_leaf_assign" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_leaf_assign.txt")" = "$(printf '3\n4\ndeclared\nagain\n5\nbranched\nasked\nset before')" ] \
   && leaf_assign_port; then
  echo "  compile_leaf_assign: identical stdout ($(tr -d '\r' < "$WORK/out_cr_leaf_assign.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_leaf_assign diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped leaf_yield "$REPO/bench/fixtures/compile_leaf_yield" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_leaf_yield.txt")" = "ok" ] \
   && leaf_yield_port; then
  echo "  compile_leaf_yield: identical stdout ($(tr -d '\r' < "$WORK/out_cr_leaf_yield.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_leaf_yield diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if [ "$HOST_OS" = windows ]; then
  : # said at compile_lib_to_unsafe
elif prelude_shipped proc_to_c "$REPO/bench/fixtures/compile_proc_to_c" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_proc_to_c.txt")" = "$(printf '[1, 3, 5, 9]\n[9, 5, 3, 1]')" ] \
   && proc_to_c_port; then
  echo "  compile_proc_to_c: identical stdout ($(tr -d '\r' < "$WORK/out_cr_proc_to_c.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_proc_to_c diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped generic_meta_proc "$REPO/bench/fixtures/compile_generic_meta_proc" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_generic_meta_proc.txt")" = "$(printf 'big')" ] \
   && generic_meta_proc_port; then
  echo "  compile_generic_meta_proc: identical stdout ($(tr -d '\r' < "$WORK/out_cr_generic_meta_proc.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_generic_meta_proc diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped leaf_arguments "$REPO/bench/fixtures/compile_leaf_arguments" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_leaf_arguments.txt")" = "$(printf 'none\nnone\nnone')" ] \
   && leaf_arguments_port; then
  echo "  compile_leaf_arguments: identical stdout ($(tr -d '\r' < "$WORK/out_cr_leaf_arguments.txt" | tr '\n' ' '))"
else
  echo "  FAIL: an argument that holds a call on an abstract leaf diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped abstract_leaf "$REPO/bench/fixtures/compile_abstract_leaf" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_abstract_leaf.txt")" = "$(printf 'none\nnone\nnone\nnone\nnone\nnone\nnone\nnone\nnone\nnone\nnone\nnone\nnone\nnone\ns\nn')" ] \
   && abstract_leaf_port; then
  echo "  compile_abstract_leaf: identical stdout ($(tr -d '\r' < "$WORK/out_cr_abstract_leaf.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a call on an abstract leaf diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped inherited_new_scope "$REPO/bench/fixtures/compile_inherited_new_scope" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_inherited_new_scope.txt")" = "$(printf 'InsCoreGlob::LinkLost\nInsErrors::StreamError\nNil\nInsErrors::StreamError\nArray(Int32)\nNil')" ] \
   && inherited_new_scope_port; then
  echo "  compile_inherited_new_scope: identical stdout ($(tr -d '\r' < "$WORK/out_cr_inherited_new_scope.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a new generated from an inherited initialize diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped inherited_new_program "$REPO/bench/fixtures/compile_inherited_new_scope" open.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_inherited_new_program.txt")" = "$(printf 'InsCoreOpen::WireLost\nInsErrors::DBError\nInsErrors::DBError\nNil\nInsCoreGlob::LinkLost\nNil')" ] \
   && inherited_new_program_port; then
  echo "  compile_inherited_new_program: identical stdout ($(tr -d '\r' < "$WORK/out_cr_inherited_new_program.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a new generated from an inherited initialize read a name of the program's imports otherwise: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped free_nil_default "$REPO/bench/fixtures/compile_free_nil_default" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_free_nil_default.txt")" = "$(printf 'nil\nnil\nnil\nArray(Int32)\nArray(String)\nnil 2\nnil 1\nArray(Bool) 2\nnil 0\nnil\nnil\nHash(String, Int32)\nArray(Float64)\n1\n1\n4\n2\n["1", "2"]\nInt32 Char')" ] \
   && refusal_shipped free_metaclass "$REPO/bench/fixtures/compile_free_nil_default" metaclass_refused.iyi prelude \
   && free_nil_default_port; then
  echo "  compile_free_nil_default: identical stdout ($(tr -d '\r' < "$WORK/out_cr_free_nil_default.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a nil argument of a union restriction with a free variable diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
mkdir -p "$WORK/broken_prelude/iyi"
printf 'def of_prelude(\nend\n' > "$WORK/broken_prelude/iyi/prelude.iyi"
if IYI_PATH="$WORK_NATIVE/broken_prelude" refusal_shipped entry_first "$REPO/bench/fixtures/compile_entry_first" main_refused.iyi prelude \
   && grep -q "expecting token ']'" "$WORK/msg_cr_entry_first.txt" && entry_first_port; then
  echo "  compile_entry_first: the entry's syntax error, not the prelude's ($(cat "$WORK/msg_cr_entry_first.txt"))"
else
  echo "  FAIL: a syntax error in the entry beside one in the prelude: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped guess_imports "$REPO/bench/fixtures/compile_guess_imports" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_guess_imports.txt")" = "$(printf 'Pieces::Part\n1\nPieces::Part\n0 Pointer(UInt8)')" ] \
   && guess_imports_port; then
  echo "  compile_guess_imports: identical stdout ($(tr -d '\r' < "$WORK/out_cr_guess_imports.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a variable guessed from a parameter's method diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped share_metaclass "$REPO/bench/fixtures/compile_share_metaclass" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_share_metaclass.txt")" = "$(printf 'fast\nslow\nnone')" ] \
   && share_metaclass_port; then
  echo "  compile_share_metaclass: identical stdout ($(tr -d '\r' < "$WORK/out_cr_share_metaclass.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a lock's block that writes a metaclass diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_var_exps "$REPO/bench/fixtures/compile_macro_var_exps" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_var_exps.txt")" = "$(printf '11,12,13\n6\n11\n1')" ] \
   && macro_var_exps_port; then
  echo "  compile_macro_var_exps: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_var_exps.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a macro variable written with expressions (%var{key.id}) diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped generic_metaclass_restriction "$REPO/bench/fixtures/compile_generic_metaclass_restriction" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_generic_metaclass_restriction.txt")" = "$(printf 'ints\nbytes\nbytes\nfloat\ngeneric Array(String)\nints\ngeneric Array(Bool)\nflags\nother')" ] \
   && generic_metaclass_restriction_port; then
  echo "  compile_generic_metaclass_restriction: identical stdout ($(tr -d '\r' < "$WORK/out_cr_generic_metaclass_restriction.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a restriction written as the metaclass of a generic instance diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_resolve_type "$REPO/bench/fixtures/compile_macro_resolve_type" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_resolve_type.txt")" = "$(printf 'Int32 1 false 1 false\nFloat64 1 true 1 false\n::Union 2 true 1 true\nArray 1 false 1 true\nHash 2 false 1 true\n\"Call\"\n\"Union\" 2 true\n\"Union\" 3 false\nfalse\ntrue\ntrue false\n[false, true, false]')" ] \
   && macro_resolve_type_port; then
  echo "  compile_macro_resolve_type: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_resolve_type.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a macro that reads the types written in its argument (resolve, type_vars, types) diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_hash_assign "$REPO/bench/fixtures/compile_macro_hash_assign" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_hash_assign.txt")" = "$(printf 'alpha 100 1\nbe 3 0\ngamma_long 11 1')" ] \
   && macro_hash_assign_port; then
  echo "  compile_macro_hash_assign: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_hash_assign.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a macro's `[]=` on a hash or named tuple literal diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped union_class_macro "$REPO/bench/fixtures/compile_union_class_macro" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_union_class_macro.txt")" = "$(printf 'plain\nplain\nfrom_row\nplain\ntuple\nplain')" ] \
   && union_class_macro_port; then
  echo "  compile_union_class_macro: identical stdout ($(tr -d '\r' < "$WORK/out_cr_union_class_macro.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a macro's `T.class` of a union diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped generic_class_union "$REPO/bench/fixtures/compile_generic_class_union" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_generic_class_union.txt")" = "$(printf 'box Box(T)\nor box (Box(T) | Kid)\nlid Box(T)\nor lid (Box(T) | Kid)\nor kid (Box(T) | Kid)')" ] \
   && generic_class_union_port; then
  echo "  compile_generic_class_union: identical stdout ($(tr -d '\r' < "$WORK/out_cr_generic_class_union.txt" | tr '\n' ' '))"
else
  echo "  FAIL: compile_generic_class_union diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped classvar_alias_literal "$REPO/bench/fixtures/compile_classvar_alias_literal" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_classvar_alias_literal.txt")" = "$(printf '4\n2\nArray(Foo | Int32 | String | Nil)\nArray(Json)\nHash(String, Json)\n[[1]]\nInt32')" ] \
   && classvar_alias_literal_port; then
  echo "  compile_classvar_alias_literal: identical stdout ($(tr -d '\r' < "$WORK/out_cr_classvar_alias_literal.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a class variable written with an alias in a literal diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped inherited_new_shadow "$REPO/bench/fixtures/compile_inherited_new_shadow" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_inherited_new_shadow.txt")" = "$(printf 'Lib::Core::Child\nLib::Errors::Base')" ] \
   && inherited_new_shadow_port; then
  echo "  compile_inherited_new_shadow: identical stdout ($(tr -d '\r' < "$WORK/out_cr_inherited_new_shadow.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a new generated from an inherited initialize read a name of a unit its file never imported: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped recursive_alias_overload "$REPO/bench/fixtures/compile_recursive_alias_overload" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_recursive_alias_overload.txt")" = "$(printf 'rec\nbytes\nrec\narr\nrec\nunion\nstr\nrec\nint array')" ] \
   && recursive_alias_overload_port; then
  echo "  compile_recursive_alias_overload: identical stdout ($(tr -d '\r' < "$WORK/out_cr_recursive_alias_overload.txt" | tr '\n' ' '))"
else
  echo "  FAIL: overloads next to a recursive alias diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped overload_imports "$REPO/bench/fixtures/compile_overload_imports" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_overload_imports.txt")" = "$(printf 'key\nnilable key\nany\nkey\nkey\nnilable key\nany')" ] \
   && overload_imports_port; then
  echo "  compile_overload_imports: identical stdout ($(tr -d '\r' < "$WORK/out_cr_overload_imports.txt" | tr '\n' ' '))"
else
  echo "  FAIL: overloads beside an alias of a union were ordered without their file's imports: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped alias_file_imports "$REPO/bench/fixtures/compile_alias_file_imports" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_alias_file_imports.txt")" = "$(printf 'true\ntrue\nfalse\nfalse\nfalse\ntrue\ntrue')" ] \
   && alias_file_imports_port; then
  echo "  compile_alias_file_imports: identical stdout ($(tr -d '\r' < "$WORK/out_cr_alias_file_imports.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a recursive alias holding an imported alias was read without its file's imports: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped virtual_self_single "$REPO/bench/fixtures/compile_virtual_self_single" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_virtual_self_single.txt")" = "$(printf '5\n5\n2\n1\n2\n1')" ] \
   && virtual_self_single_port; then
  echo "  compile_virtual_self_single: identical stdout ($(tr -d '\r' < "$WORK/out_cr_virtual_self_single.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a receiverless call on a virtual self one subclass answers diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_named_tuple_index "$REPO/bench/fixtures/compile_macro_named_tuple_index" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_named_tuple_index.txt")" = "$(printf 'a:Int32 b:(String | Nil) nil false\nx:Array(Int64) nil true\nplain\nb c:Int32 e?:Char b:Bool nil false\nNamedTuple("b c": Int32, "e?": Char, d: Bool)\n[b c, e?]\nb c=Int32\nq"t=Char\n[b c, d:e]\nb c=Int32\nd:e=String\n[f:g]')" ] \
   && macro_named_tuple_index_port; then
  echo "  compile_macro_named_tuple_index: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_named_tuple_index.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a macro's `T[name]` of a named tuple diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_annotation_kinds "$REPO/bench/fixtures/compile_macro_annotation_kinds" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_annotation_kinds.txt" | tr '\n' ' ')" = '[@[Tag(1)], @[Tag(3)], @[Note(2)]] [@[Tag(4)], @[Tag(6)], @[Note(5)]] [@[Tag(4)], @[Tag(6)]] [@[Tag(1)], @[Tag(3)], @[Note(2)]] [@[Tag(7)], @[Tag(9)], @[Note(8)]] [] ' ] \
   && macro_annotation_kinds_port; then
  echo "  compile_macro_annotation_kinds: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_annotation_kinds.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a def's, a parameter's or an instance variable's annotations diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_generic_queries "$REPO/bench/fixtures/compile_macro_generic_queries" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_generic_queries.txt" | tr '\n' ' ')" = '[Tuple(Int32, String)] 1 false false false false false true ' ] \
   && macro_generic_queries_port; then
  echo "  compile_macro_generic_queries: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_generic_queries.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a macro's type arguments or inner pointers of a generic diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped named_overloads "$REPO/bench/fixtures/compile_named_overloads" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_named_overloads.txt" | tr '\n' ' ')" = '101 1001 12 second 5 30 number text Proc(Int32, Nil) 4 9.0 635 meter 32 gauge fill meter 32 meter 32 gauge 64 dial 64 dial 64 sensor 64 sensor 32 ' ] \
   && named_overloads_port; then
  echo "  compile_named_overloads: identical stdout ($(tr -d '\r' < "$WORK/out_cr_named_overloads.txt" | tr '\n' ' '))"
else
  echo "  FAIL: an overload told by its named parameters diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped union_metaclass "$REPO/bench/fixtures/compile_union_metaclass" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_union_metaclass.txt")" = "$(printf 'string\nstring?\nint32?\nstring?\n(Int32 | Nil)\ntrue')" ] \
   && union_metaclass_port; then
  echo "  compile_union_metaclass: identical stdout ($(tr -d '\r' < "$WORK/out_cr_union_metaclass.txt" | tr '\n' ' '))"
else
  echo "  FAIL: the metaclass of a union diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped storage_places "$REPO/bench/fixtures/compile_storage_places" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_storage_places.txt" | head -24 | tr '\n' ' ')" = '5 2.5 2 5 true Nil 9 8 6 1 4 2 16 5 five I7 I8 [-3, 1.5] Right 5 5 8 {8, true} 9 ' ] \
   && storage_places_port; then
  echo "  compile_storage_places: identical stdout ($(tr -d '\r' < "$WORK/out_cr_storage_places.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a constant's or a variable's storage diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped error_contract_virtual "$REPO/bench/fixtures/compile_error_contract_virtual" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_error_contract_virtual.txt")" = "$(printf 'Sub\nUnable')" ] \
   && error_contract_virtual_port; then
  echo "  compile_error_contract_virtual: identical stdout ($(tr -d '\r' < "$WORK/out_cr_error_contract_virtual.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a def declared to answer an error type diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped union_storage "$REPO/bench/fixtures/compile_union_storage" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_union_storage.txt" | head -32 | tr '\n' ' ')" = '5 whole {1, "x"} text  {1, "y"} 1.5 real {1, "z"} 1.5 real {1, "z"}  small {2, "s"} (Float64 | Int32 | String | Nil) (String | Nil) 7 7 170141183460469231731687303715884105727 seven seven 170141183460469231731687303715884105727 7.5 7.5 170141183460469231731687303715884105727 24 16 8 48 4 only ' ] \
   && union_storage_port; then
  echo "  compile_union_storage: identical stdout ($(tr -d '\r' < "$WORK/out_cr_union_storage.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a union's storage diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped moved_package "$REPO/bench/fixtures/compile_moved_package" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_moved_package.txt")" = "$(printf 'codec\ncodec')" ] \
   && moved_package_port; then
  echo "  compile_moved_package: identical stdout and warnings ($(tr -d '\r' < "$WORK/out_cr_moved_package.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a module of the program's own package by its old name diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped alias_overload_trait_parent "$REPO/bench/fixtures/compile_alias_overload_trait_parent" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_alias_overload_trait_parent.txt")" = "$(printf 'bytes\narray\nstring\narray\ndeque\npair\npair\narray')" ] \
   && alias_overload_trait_parent_port; then
  echo "  compile_alias_overload_trait_parent: identical stdout ($(tr -d '\r' < "$WORK/out_cr_alias_overload_trait_parent.txt" | tr '\n' ' '))"
else
  echo "  FAIL: overloads compared through an alias diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped c_layouts "$REPO/bench/fixtures/compile_c_layouts" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_c_layouts.txt" | head -24 | tr '\n' ' ')" = '22 32 26 1 1 254 3 4 -2 4 3 -2 0 4 UInt16 10 1 9 3 3 5 6 7 16 ' ] \
   && c_layouts_port; then
  echo "  compile_c_layouts: identical stdout ($(tr -d '\r' < "$WORK/out_cr_c_layouts.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a C struct's layout diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped free_union_virtual "$REPO/bench/fixtures/compile_free_union_virtual" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_free_union_virtual.txt")" = "$(printf 'rows\ntrue\nrows\nempty\nderived\nderived\nNil\ntrue\ntrue\nderived')" ] \
   && free_union_virtual_port; then
  echo "  compile_free_union_virtual: identical stdout ($(tr -d '\r' < "$WORK/out_cr_free_union_virtual.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a union in the return type of a def with free variables diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped c_procs "$REPO/bench/fixtures/compile_c_procs" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_c_procs.txt" | head -22 | tr '\n' ' ')" = '16 30 300 8 9 15 3 7 200 24 9 1 200 7 200 42 true 21 Proc(Int32, Int32) 5 8 2 ' ] \
   && c_procs_port; then
  echo "  compile_c_procs: identical stdout ($(tr -d '\r' < "$WORK/out_cr_c_procs.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a proc that goes to C or comes from it diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
NUMBER_EQUALITY='true false false true false false true false false true false true true false false true false false true false false false true false true true true true true true false three a b false 1 2 false 1 2 false 1 2 false 1 2 false 1 -1 -300 60000 -294967295 5 -1 2 1 165675008 -1981808640 0 0 '
if number_equality_shipped imported && number_equality_shipped main && number_equality_port; then
  echo "  compile_number_equality: identical stdout, with std/int and std/float and without"
else
  echo "  FAIL: two equal numbers without std/int: $(tr -d '\r' < "$WORK/out_cr_number_equality.txt" | tr '\n' ' ') $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped number_pairs "$NUMBER_PAIRS_DIR" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_number_pairs.txt" | tr '\n' ' ')" = 'true true false false true true true false false false false true true true true true true true true false true false false true true ' ] \
   && number_pairs_refused shipped && number_pairs_port; then
  echo "  compile_number_pairs: identical stdout, and five comparisons refused with the module that has them"
else
  echo "  FAIL: a comparison of two number types diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped c_struct_values "$REPO/bench/fixtures/compile_c_struct_values" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_c_struct_values.txt" | tr '\n' ' ')" = '13 -6 3 4 2.5 7 1.25 3.5 2.5 1.5 1.0 2.0 4.0 4.0 3.0 321 20 300 1 44 7 9 41 4 1065353216 3 43.25 4 13 4 -6934995002749 -6934995002749 1241 4 0 60 ' ] \
   && c_struct_values_port; then
  echo "  compile_c_struct_values: identical stdout ($(tr -d '\r' < "$WORK/out_cr_c_struct_values.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a C struct by value diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if [ "$HOST_OS" = windows ]; then
  host_limited "selfhost_compile: compile_c_struct_libc calls div and cabs, which the native linker's import table does not list"
elif prelude_shipped c_struct_libc "$REPO/bench/fixtures/compile_c_struct_libc" main.iyi \
   && [ "$(tr '\n' ' ' < "$WORK/out_cr_c_struct_libc.txt")" = '-3 -2 1000000000000 7 49 55 49 5.0 4.0 3.0 10.0 6.0 -8.0 4.0 2 ' ] \
   && c_struct_libc_port; then
  echo "  compile_c_struct_libc: identical stdout ($(tr '\n' ' ' < "$WORK/out_cr_c_struct_libc.txt"))"
else
  echo "  FAIL: a C struct to or from the C library diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if atomic_float_port; then
  echo "  compile_atomic_float: $(tr -d '\r' < "$WORK/out_iyi_atomic_float.txt" | tr '\n' ' ')"
else
  echo "  FAIL: an atomic operation on a float: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if as_written_port; then
  echo "  compile_as_written: $(wc -l < "$AW_DIR/expected.txt" | tr -d ' ') lines of a program's own names written by a library, and $(wc -l < "$AW_DIR/refused.txt" | tr -d ' ') refusals"
else
  echo "  FAIL: a name a macro read from a signature: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped proc_pointers "$REPO/bench/fixtures/compile_proc_pointers" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_proc_pointers.txt" | head -7 | tr '\n' ' ')" = '7 Proc(Int32, Int32) 13 7 54 21 50 ' ] \
   && proc_pointers_port; then
  echo "  compile_proc_pointers: identical stdout ($(tr -d '\r' < "$WORK/out_cr_proc_pointers.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a proc pointer on a value diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if [ "$HOST_OS" = windows ]; then
  host_limited "selfhost_compile: compile_lib_out calls frexp, which the native linker's import table does not list"
elif prelude_shipped lib_out "$REPO/bench/fixtures/compile_lib_out" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_lib_out.txt" | head -5 | tr '\n' ' ')" = '0.5 1 4 2 0.75 0.75 1 -1 2 0.625 5 ' ] \
   && lib_out_port; then
  echo "  compile_lib_out: identical stdout ($(tr -d '\r' < "$WORK/out_cr_lib_out.txt" | tr '\n' ' '))"
else
  echo "  FAIL: an \`out\` argument diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped lib_alias "$REPO/bench/fixtures/compile_lib_alias" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_lib_alias.txt")" = "$(printf 'true\nfalse\n7\n4\n6\nInt32')" ] \
   && lib_alias_port; then
  echo "  compile_lib_alias: identical stdout ($(tr -d '\r' < "$WORK/out_cr_lib_alias.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a lib's alias or typedef diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if [ "$HOST_OS" = windows ]; then
  host_limited "selfhost_compile: compile_lib_varargs calls snprintf, which the native linker's import table does not list"
elif prelude_shipped lib_varargs "$REPO/bench/fixtures/compile_lib_varargs" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_lib_varargs.txt")" = "$(printf '1.500\n-2.250\n-3\n200\n-300\n60000\n-70000\n4000000000\n-5000000000\n1\n0\nx\n200\n0\n-1 0.5 255 1.5 -2 2.5 65535 3.5 1\n3\n4\n2.5')" ] \
   && lib_varargs_port; then
  echo "  compile_lib_varargs: identical stdout ($(tr -d '\r' < "$WORK/out_cr_lib_varargs.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a variadic argument diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped class_splat "$REPO/bench/fixtures/compile_class_splat" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_class_splat.txt" | head -5 | tr '\n' ' ')" = 'Tuple(Int32, Char) Tuple(Int32) Tuple(Int32, Char) Array(Tuple(Int32, Char)) 2 ' ] \
   && class_splat_port; then
  echo "  compile_class_splat: identical stdout ($(tr -d '\r' < "$WORK/out_cr_class_splat.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a splatted type parameter of a generic type diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped pointer_numbers "$REPO/bench/fixtures/compile_pointer_numbers" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_pointer_numbers.txt" | tr '\n' ' ')" = '5 7 -3 1 65535 3.0 2.0 9 8 9 200 6 65000 16 5 Int64 3 ' ] \
   && pointer_numbers_port; then
  echo "  compile_pointer_numbers: identical stdout ($(tr -d '\r' < "$WORK/out_cr_pointer_numbers.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a number a pointer's instruction takes diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped float32_literal "$REPO/bench/fixtures/compile_float32_literal" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_float32_literal.txt" | head -8 | tr '\n' ' ')" = '1.0000001 1.0000001 -1.0000001 1.0000001 16777218.0 halfway, a little above it, a little below it 1.0 1.0000001 ' ] \
   && float32_literal_port; then
  echo "  compile_float32_literal: identical stdout ($(tr -d '\r' < "$WORK/out_cr_float32_literal.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a Float32 literal diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped block_input_virtual "$REPO/bench/fixtures/compile_block_input_virtual" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_block_input_virtual.txt")" = "$(printf 'rows\n4\nempty\nderived\nrows\nrows\ndone\nderived')" ] \
   && block_input_virtual_port; then
  echo "  compile_block_input_virtual: identical stdout ($(tr -d '\r' < "$WORK/out_cr_block_input_virtual.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a block parameter's class diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if macro_listing_refusals_port; then
  echo "  compile_macro_listings: the lists short of an instance are refused"
else
  echo "  FAIL: compile_macro_listings: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
for typing in $TYPING_FIXTURES $FRONT_FIXTURES; do
  rm -f "$WORK/why"
  if prelude_shipped "$typing" "$REPO/bench/fixtures/compile_$typing" main.iyi && [ -s "$WORK/out_cr_$typing.txt" ] \
     && typing_port "$typing"; then
    echo "  compile_$typing: identical stdout ($(wc -l < "$WORK/out_cr_$typing.txt" | tr -d ' ') lines)"
  else
    echo "  FAIL: compile_$typing diverged: $(cat "$WORK/why" 2>/dev/null)"
    status=1
  fi
done
rm -f "$WORK/why"
if refusal_shipped proc_output_refused "$REPO/bench/fixtures/compile_proc_block_output" refused.iyi prelude \
   && proc_output_refused_port && macro_union_instances_refused; then
  echo "  a proc result no written arrow takes and a union a generic's instances merge in: refused"
else
  echo "  FAIL: compile_proc_block_output or compile_macro_union_instances is not refused: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
# When a call reads its arguments and its receiver (SPEC III.14). The language's answers are in the fixture's expected files and
# not the shipped compiler's, whose own are kept beside them: a shipped compiler that answers otherwise is told here.
rm -f "$WORK/why"
if argument_order_shipped && argument_order_port && argument_receiver_port && argument_copies_port; then
  echo "  compile_argument_order: the language's answers at both tiers ($(wc -l < "$AO_DIR/expected.txt" | tr -d ' ') lines of arguments, $(wc -l < "$AO_DIR/expected-receiver.txt" | tr -d ' ') of receivers in thread-locals), the shipped compiler's its own, and no copy where nothing changes"
else
  echo "  FAIL: compile_argument_order: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if generic_module_walk_refusals_port; then
  echo "  compile_generic_module_walk: three blocks refused as the shipped compiler refuses them"
else
  echo "  FAIL: compile_generic_module_walk: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped macro_type_class "$REPO/bench/fixtures/compile_macro_type_class" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_type_class.txt")" = "$(printf 'builds\nplain\nplain\nplain\n0\n0\n1\n2\n3\nnone\nInt32\nString, Int32\nInt32, String\nArray(Int32)\ntuple of 2\nother\nother')" ] \
   && macro_type_class_port; then
  echo "  compile_macro_type_class: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_type_class.txt" | tr '\n' ' '))"
else
  echo "  FAIL: T.class or T.type_vars in a macro diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
for methods in "written_literals two" "macro_collections [3, 1, 2]" "macro_strings ['h', 'e', 'l', 'l', 'o', ',', ' ', 'w', 'o', 'r', 'l', 'd', '\\n', 'a', 'g', 'a', 'i', 'n', ':', 'x'] of ::Char" "macro_node_fields foo"; do
  stem="${methods%% *}"
  if prelude_shipped "$stem" "$REPO/bench/fixtures/compile_$stem" main.iyi \
     && [ "$(tr -d '\r' < "$WORK/out_cr_$stem.txt" | head -1)" = "${methods#* }" ] && "${stem}_port"; then
    echo "  compile_$stem: identical stdout ($(wc -l < "$WORK/out_cr_$stem.txt" | tr -d ' ') lines)"
  else
    echo "  FAIL: the $stem of macro code diverged: $(cat "$WORK/why" 2>/dev/null)"
    cat "$WORK/cr_$stem.log" 2>/dev/null
    status=1
  fi
  rm -f "$WORK/why"
done
if prelude_shipped macro_numbers "$REPO/bench/fixtures/compile_macro_numbers" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_macro_numbers.txt" | head -6 | tr '\n' ' ')" = "3.5 Float64 3.5 4.5 1.0 3.75 " ] \
   && macro_numbers_port; then
  echo "  compile_macro_numbers: identical stdout ($(tr -d '\r' < "$WORK/out_cr_macro_numbers.txt" | tr '\n' ' '))"
else
  echo "  FAIL: the numbers of macro code diverged: $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_macro_numbers.log" 2>/dev/null
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped settled_returns "$REPO/bench/fixtures/compile_settled_returns" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_settled_returns.txt")" = "$(printf '1\nfound\nmissing\nno names')" ] \
   && settled_returns_port; then
  echo "  compile_settled_returns: identical stdout ($(tr -d '\r' < "$WORK/out_cr_settled_returns.txt" | tr '\n' ' '))"
else
  echo "  FAIL: the values a block returns while its writer settles diverged: $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_settled_returns.log" 2>/dev/null
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped top_self "$REPO/bench/fixtures/compile_top_self" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_top_self.txt")" = "$(printf '1\n2\n3\n7\n4\n5\n3\nby a macro')" ] \
   && top_self_port; then
  echo "  compile_top_self: identical stdout ($(tr -d '\r' < "$WORK/out_cr_top_self.txt" | tr '\n' ' '))"
else
  echo "  FAIL: the defs on self of a file's top level diverged: $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_top_self.log" 2>/dev/null
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped import_in_body "$REPO/bench/fixtures/compile_import_in_body" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_import_in_body.txt")" = "$(printf "7\n7\n8\n1\ntool\ntool\ntool\nthe file's tool")" ] \
   && import_in_body_port; then
  echo "  compile_import_in_body: identical stdout ($(tr -d '\r' < "$WORK/out_cr_import_in_body.txt" | tr '\n' ' '))"
else
  echo "  FAIL: the names an import in a type's body brings diverged: $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_import_in_body.log" 2>/dev/null
  status=1
fi
rm -f "$WORK/why"
if mod_pair_shipped mod_packages main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_mod_packages.txt")" = "$(printf "hello from liba v1.1.0, util says liba's util\ngreen\nhello from liba v1.1.0, util says liba's util / green\next of libc, libc's util\nliba's util\nthe program's util")" ] \
   && mod_packages_port; then
  echo "  compile_mod_packages: identical stdout and iyi.sum ($(tr -d '\r' < "$WORK/out_cr_mod_packages.txt" | head -n 1)); the manifest's refusals are the shipped compiler's"
else
  echo "  FAIL: an iyi.mod's requirements diverged: $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_mod_packages.log" 2>/dev/null
  status=1
fi
rm -f "$WORK/why"
if mod_mirror_setup && mod_fetch_build shipped "$WORK/mm_h" \
   && [ "$(tr -d '\r' < "$WORK/mm_h/out.txt" | head -n 1)" = "hello from liba v1.1.0, util says liba's util" ] \
   && mod_fetch_port; then
  echo "  compile_mod_fetch: the requirements are cloned from the mirror at their tags, sum to the same iyi.sum, and the second build needs no mirror"
else
  echo "  FAIL: a fetch of requirements diverged: $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/mm_h/build.log" "$WORK/mm_p/build.log" 2>/dev/null | head -20
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped global_main "$GP_DIR" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_global_main.txt")" = "$(printf 'App::Base::Base\n5\n3\n9\n7\n8\nApp::Base::Base\nmacro sees ::Base\nInt32\nmacro sees an alias')" ] \
   && prelude_shipped global_own "$GP_DIR" own_ok.iyi && [ "$(tr -d '\r' < "$WORK/out_cr_global_own.txt")" = "$(printf 'App::Base::Base\n5\nunread')" ] \
   && prelude_shipped global_lone "$GP_DIR" lone.iyi && [ "$(tr -d '\r' < "$WORK/out_cr_global_lone.txt")" = "$(printf 'App::Base::Base\n7')" ] \
   && prelude_shipped global_parents "$GP_DIR" parents.iyi && [ "$(tr -d '\r' < "$WORK/out_cr_global_parents.txt")" = "$(printf '4\nApp::Base::Base')" ] \
   && refusal_shipped global_wall "$GP_DIR" wall_refused.iyi prelude && grep -q "is not imported here" "$WORK/msg_cr_global_wall.txt" \
   && global_path_port; then
  echo "  compile_global_path: identical stdout ($(tr -d '\r' < "$WORK/out_cr_global_main.txt" | tr '\n' ' ')) and the same refusal of a file with a header that does not import the name"
else
  echo "  FAIL: a global path through an import diverged: $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_global_main.log" 2>/dev/null
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped names_path "$MN_DIR" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_names_path.txt")" = "$(printf '7\nroot-T\n0\nroot-full u\nown-go\nroot-T 7\nArray(Shape::T)\nown-go\n13\n7\n7\n9\nroot-T\n7\nroot-T')" ] \
   && refusal_shipped names_own "$MN_DIR" own_refused.iyi prelude && grep -q "undefined method 'go' for Refused::Shape:Module" "$WORK/msg_cr_names_own.txt" \
   && refusal_shipped names_bare "$MN_DIR" bare_refused.iyi prelude && grep -q "undefined constant Shape::LIMIT" "$WORK/msg_cr_names_bare.txt" \
   && module_names_port; then
  echo "  compile_module_names: identical stdout ($(tr -d '\r' < "$WORK/out_cr_names_path.txt" | tr '\n' ' ')) and the same refusals where a module's name is that of one it imports"
else
  echo "  FAIL: a path through a module named like its import diverged: $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_names_path.log" 2>/dev/null
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped root_names "$RN_DIR" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_root_names.txt")" = "$(printf 'a total 2\na total 3\na pick 4\nentry pick s\nb deep t\na deep 5\nentry deep true\na total 6, d total u, entry pick v\na total 7, a pick 8, b deep z\nentry both 8\na total 9\nentry total 1')" ] \
   && refusal_shipped root_clash "$RN_DIR" clash_refused.iyi prelude && grep -q "'pick' is ambiguous here: it is exported by both Main::A and Main::F" "$WORK/msg_cr_root_clash.txt" \
   && refusal_shipped root_global "$RN_DIR" global_refused.iyi prelude && grep -q "undefined method 'pick' for top-level" "$WORK/msg_cr_root_global.txt" \
   && refusal_shipped root_cast "$RN_DIR" cast_refused.iyi prelude && grep -q "undefined method 'wide'" "$WORK/msg_cr_root_cast.txt" \
   && root_names_port; then
  echo "  compile_root_names: identical stdout ($(tr -d '\r' < "$WORK/out_cr_root_names.txt" | tr '\n' ' ')) and the same refusals of a name two imports take, of a \`::\` call at the top level and of a number cast for the module around a call"
else
  echo "  FAIL: a call by a name the scopes around it share diverged: $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_root_names.log" 2>/dev/null
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped scope_owned "$SO_DIR" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_scope_owned.txt")" = "$(printf 'root told\nroot told, root mixed, root inside, root inner\nroot told, root mixed, root inside, root inner\nbox beside\nroot lit\nroot shared\ny wide\ngen body\ngen body\ny body\ngen body\ngen body')" ] \
   && scope_owned_port; then
  echo "  compile_scope_owned: identical stdout ($(tr -d '\r' < "$WORK/out_cr_scope_owned.txt" | tr '\n' ' '))"
else
  echo "  FAIL: a call a module around it has only in part diverged: $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_scope_owned.log" 2>/dev/null
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped outer_names "$ON_DIR" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_outer_names.txt")" = "$(printf 'y name\ny T\nnamed y T')" ] \
   && refusal_shipped outer_wall "$ON_DIR" refused.iyi prelude && grep -q "is not imported here" "$WORK/msg_cr_outer_wall.txt" \
   && outer_names_port; then
  echo "  compile_outer_names: identical stdout ($(tr -d '\r' < "$WORK/out_cr_outer_names.txt" | tr '\n' ' ')) and the same refusal of a name the file does not reach"
else
  echo "  FAIL: a name a module around the file imports diverged: $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_outer_names.log" 2>/dev/null
  status=1
fi
rm -f "$WORK/why"
if prelude_shipped template_names "$TN_DIR" main.iyi \
   && [ "$(tr -d '\r' < "$WORK/out_cr_template_names.txt")" = "item item kit kit mine" ] \
   && template_names_port; then
  echo "  compile_template_names: identical stdout ($(tr -d '\r' < "$WORK/out_cr_template_names.txt"))"
else
  echo "  FAIL: the names a template writes diverged: $(cat "$WORK/why" 2>/dev/null)"
  cat "$WORK/cr_template_names.log" 2>/dev/null
  status=1
fi
rm -f "$WORK/why"
if init_rank_shipped finished_loaded "$FR_DIR" loaded.iyi && init_rank_shipped finished_late "$FR_DIR" loaded_late.iyi \
   && init_rank_shipped finished_dir "$FR_DIR" other_dir.iyi \
   && [ "$(cat "$WORK/out_cr_finished_loaded.txt")" = XE ] && [ "$(cat "$WORK/out_cr_finished_late.txt")" = XE ] \
   && [ "$(cat "$WORK/out_cr_finished_dir.txt")" = SWE ] \
   && init_rank_shipped finished_first "$FR_DIR" first_refused.iyi && [ "$(cat "$WORK/out_cr_finished_first.txt")" = EX ] \
   && finished_port; then
  echo "  compile_finished_require: identical stdout ($(cat "$WORK/out_cr_finished_loaded.txt"), $(cat "$WORK/out_cr_finished_late.txt"), $(cat "$WORK/out_cr_finished_dir.txt")); the file a hook loads first runs after the program, as hosted ($(cat "$WORK/out_cr_finished_first.txt"))"
else
  echo "  FAIL: a require a macro finished hook writes diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"

echo
echo "== 3. Dependency floor verification: the native linker's executables link no libgc and nothing beyond the floor"
floor_matched=0
for fixture in "${FIXTURES[@]}"; do
  base="$(basename "$fixture" .iyi)"
  iyi_bin="$WORK/iyi_${base}$EXE"
  [ -x "$iyi_bin" ] || continue

  case "$HOST_OS" in
    darwin)
      if ! command -v otool >/dev/null 2>&1; then
        echo "  FAIL: otool not found; the dependency floor of $base cannot be measured"
        status=1
        continue
      fi
      libs="$(otool -L "$iyi_bin" | awk 'NR > 1 { print $1 }' | tr '\n' ' ')"
      if [ "$libs" != "/usr/lib/libSystem.B.dylib " ]; then
        echo "  FAIL: $base links more than libSystem: $libs"
        status=1
        continue
      fi
      ;;
    linux)
      if ! command -v readelf >/dev/null 2>&1; then
        echo "  FAIL: readelf not found; the dependency floor of $base cannot be measured"
        status=1
        continue
      fi
      # A static ELF: no interpreter and no library.
      if readelf -l "$iyi_bin" | grep -q 'INTERP' || readelf -d "$iyi_bin" | grep -q '(NEEDED)'; then
        echo "  FAIL: $base is not a static executable: $(readelf -d "$iyi_bin" | sed -n 's/.*(NEEDED).*\[\(.*\)\].*/\1/p' | tr '\n' ' ')"
        status=1
        continue
      fi
      ;;
    windows)
      if command -v llvm-readobj >/dev/null 2>&1; then
        needed="$(llvm-readobj --coff-imports "$(native_path "$iyi_bin")" 2>"$WORK/imports.err" | sed -n 's/^ *Name: *\([^ ]*\.dll\).*/\1/Ip')" || {
          cat "$WORK/imports.err"; status=1; continue;
        }
      elif command -v objdump >/dev/null 2>&1; then
        needed="$(objdump -p "$(native_path "$iyi_bin")" 2>"$WORK/imports.err" | sed -n 's/^.*DLL Name: *\([^ ]*\).*/\1/Ip')" || {
          cat "$WORK/imports.err"; status=1; continue;
        }
      else
        echo "  FAIL: llvm-readobj or objdump is required to measure the PE dependency floor"
        status=1
        continue
      fi
      # The floor's DLLs (src/compiler/native/link/pe_imports.iyi), and no other.
      outside="$(printf '%s\n' "$needed" | awk 'NF { n = tolower($1); if (n != "kernel32.dll" && n != "ucrtbase.dll" && n != "advapi32.dll" && n != "crypt32.dll" && n != "ws2_32.dll") print n }')"
      if [ -n "$outside" ]; then
        echo "  FAIL: $base imports a DLL outside the floor: $outside"
        status=1
        continue
      fi
      ;;
  esac
  floor_matched=$((floor_matched + 1))
done
echo "  Dependency floor summary: $floor_matched/$total binaries link no libgc and nothing beyond the platform floor"

echo
echo "== 5. Malformed input and error refusal checks"
refusals=0
# 1. Syntax error properly refused
set +e
printf '%s\n' "fun main : Int32; (1 + ; end" > "$WORK/bad_syntax.iyi"
port_compile "$WORK_NATIVE/bad1$EXE" "$WORK_NATIVE/bad_syntax.iyi" > "$WORK/err1.log" 2>&1
rc1=$?
set -e
if [ "$rc1" -ne 0 ] && [ ! -e "$WORK/bad1$EXE" ]; then
  echo "  properly refused: malformed syntax rejected (rc=$rc1)"
  refusals=$((refusals + 1))
else
  echo "  FAIL: malformed syntax was not refused"
  status=1
fi

# 2. Missing input file properly refused
set +e
port_compile "$WORK_NATIVE/bad2$EXE" "$WORK_NATIVE/non_existent_file_12345.iyi" > "$WORK/err2.log" 2>&1
rc2=$?
set -e
if [ "$rc2" -ne 0 ]; then
  echo "  properly refused: missing input file rejected (rc=$rc2)"
  refusals=$((refusals + 1))
else
  echo "  FAIL: missing file was not refused"
  status=1
fi

# refusal_parity LABEL FIXTURE [HOSTED ARGS...]: the shipped compiler and the pure compiler both refuse FIXTURE, exit 1,
# with the same message. Without --prelude=empty the shipped compiler reads its prelude, and so does the pure one.
refusal_parity() {
  local label="$1" fixture="$2" shipped_rc=0 selfhost_rc=0 shipped_msg selfhost_msg prelude=--prelude
  shift 2
  [ "${1:-}" = --prelude=empty ] && prelude=""
  rm -f "$WORK/refused$EXE"
  "$IYI" build "$@" -o "$WORK_NATIVE/shipped_refused$EXE" "$REPO_NATIVE/$fixture" > "$WORK/shipped_refused.log" 2>&1 || shipped_rc=$?
  port_compile "$WORK_NATIVE/refused$EXE" "$REPO_NATIVE/$fixture" ${prelude:+"$prelude"} > "$WORK/selfhost_refused.log" 2>&1 || selfhost_rc=$?
  shipped_msg=$(hosted_message "$WORK/shipped_refused.log")
  selfhost_msg=$(port_message "$WORK/selfhost_refused.log")
  if [ "$selfhost_rc" -eq 1 ] && [ "$shipped_rc" -eq 1 ] && [ ! -e "$WORK/refused$EXE" ] && \
     [ -n "$shipped_msg" ] && [ "$selfhost_msg" = "$shipped_msg" ]; then
    echo "  properly refused: $label, same message and exit (rc=$selfhost_rc)"
    refusals=$((refusals + 1))
  else
    echo "  FAIL: $label: pure iyi rc=$selfhost_rc, shipped rc=$shipped_rc"
    echo "    pure iyi: $selfhost_msg"
    echo "    shipped:  $shipped_msg"
    status=1
  fi
}

# 3. A missing import.
refusal_parity "missing import" bench/fixtures/compile_missing_import.iyi --prelude=empty
# 4. An undefined type inside a generic class. A pass that skipped generic classes made this compile cleanly while the
# shipped compiler rejected it, so the refusal is compared rather than assumed.
refusal_parity "undefined type in a generic class" bench/fixtures/compile_undefined_type.iyi --prelude=empty
# 5. An explicit raise with no rescue and no raise defined.
refusal_parity "explicit raise with no rescue" bench/fixtures/compile_raise_norescue.iyi --prelude=empty
# 6. An implicit raise: compile_implicit_raise calls __crystal_raise, which the pipeline does not supply.
refusal_parity "implicit raise with no runtime" bench/fixtures/compile_implicit_raise.iyi --prelude=empty
# 7. A rescue under the default prelude, with no prelude method redefined.
refusal_parity "rescue" bench/fixtures/compile_rescue_refused.iyi
# 7b. A generic class that includes a module including another with an initialize: `new` with no argument.
refusal_parity "no-argument new of a generic class with an initialize reached through nested modules" bench/fixtures/compile_generic_nested_new_refused.iyi --prelude=empty
# 8. An instance variable that no declaration names and no typed assignment gives a type to.
refusal_parity "untyped instance variable store" bench/fixtures/compile_ivar_untyped_refused.iyi --prelude=empty
# 8c. A declaration written inside a block, a branch or a macro's expansion in one, and an instance variable assigned in
# a type body's block, are refused with the hosted sentences: a def, a class, a constant, an include.
refusal_parity "a def in a block" bench/fixtures/compile_dynamic_def.iyi --prelude=empty
refusal_parity "a class in a branch" bench/fixtures/compile_dynamic_class.iyi --prelude=empty
refusal_parity "a constant in a block" bench/fixtures/compile_dynamic_const.iyi --prelude=empty
refusal_parity "an include in a branch" bench/fixtures/compile_dynamic_include.iyi --prelude=empty
refusal_parity "a def a macro writes in a block" bench/fixtures/compile_dynamic_macro.iyi --prelude=empty
refusal_parity "an instance variable assigned in a type body's block" bench/fixtures/compile_dynamic_ivar.iyi --prelude=empty
refusal_parity "a class variable assigned in a type body's block" bench/fixtures/compile_dynamic_cvar.iyi --prelude=empty
refusal_parity "a variable of an included generic module no guess gives a type" bench/fixtures/compile_generic_guess_refused.iyi --prelude=empty
# 8f. A parameter that is assigned to a variable of its own type takes that type as its restriction, and one whose default is nil
# gives its variable the type Nil.
refusal_parity "a parameter assigned in both branches of a condition takes no restriction" bench/fixtures/compile_restriction_conditional_refused.iyi --prelude=empty
refusal_parity "an instance variable assigned a parameter whose default is nil" bench/fixtures/compile_ivar_nil_default_refused.iyi --prelude=empty

# 8b. An enum declared twice, the second with a member: hosted refuses "can't reopen enum and add more constants to it".
refusal_parity "enum reopened with a member" bench/fixtures/compile_enum_reopen.iyi --prelude=empty
refusal_parity "enum reopened with members a macro writes" bench/fixtures/compile_enum_reopen_macro.iyi --prelude=empty
refusal_parity "enum reopened with another base type" bench/fixtures/compile_enum_base.iyi --prelude=empty
refusal_parity "enum with an alias of a String as its base type" bench/fixtures/compile_enum_alias_refused.iyi --prelude=empty
refusal_parity "enum with an alias of a namespaced Int32 as its base type" bench/fixtures/compile_enum_alias_named_refused.iyi --prelude=empty
# 8g. What the typing rules refuse: a proc of a narrower result, a guess from a parameter assigned before, a class of a
# metaclass value whose initialize another count of arguments takes, a root type as a variable's, a cast of a splat's member,
# and another class for the `self` of a generic module's def.
refusal_parity "a proc of a subclass's result" bench/fixtures/compile_proc_covariant_refused.iyi
refusal_parity "a named argument past the type a NamedTuple's member bound" bench/fixtures/compile_named_member_refused.iyi
refusal_parity "a visibility modifier before a call that is no macro's" bench/fixtures/compile_call_modifier_refused.iyi
refusal_parity "self in a generic class's instance variable value" bench/fixtures/compile_generic_self_refused.iyi
refusal_parity "a free variable only the return type names" bench/fixtures/compile_unbound_return_refused.iyi
refusal_parity "a block's parameter written _" bench/fixtures/compile_block_underscore_refused.iyi
refusal_parity "an instance variable assigned itself in a proc" bench/fixtures/compile_proc_self_assign_refused.iyi
refusal_parity "an instance variable declared in a proc" bench/fixtures/compile_proc_declares_refused.iyi
refusal_parity "an instance variable in a proc of a class method" bench/fixtures/compile_proc_metaclass_ivar_refused.iyi
refusal_parity "too many type arguments in a restriction" bench/fixtures/compile_argument_count_refused.iyi
refusal_parity "a name only a file a module requires imported" bench/fixtures/compile_required_import_refused.iyi
refusal_parity "a module's class object stored as that of a module it includes" bench/fixtures/compile_module_object_refused.iyi
refusal_parity "a G(M) that would hold itself, compared with another overload" bench/fixtures/compile_unsized_overload_refused.iyi
refusal_parity "a super of an initialize the superclass's module writes" bench/fixtures/compile_super_initialize_refused.iyi
refusal_parity "an instance variable assigned a parameter the initialize assigned" bench/fixtures/compile_param_reassigned_refused.iyi
refusal_parity "a new on a class value whose subclass a module gives its initialize" bench/fixtures/compile_module_initialize_refused.iyi
refusal_parity "a variable of a root type" bench/fixtures/compile_root_variable_refused.iyi
refusal_parity "a union written as a value of a type no variable holds" bench/fixtures/compile_value_union_refused.iyi
refusal_parity "a union written as a value of a bare generic" bench/fixtures/compile_value_union_generic_refused.iyi
refusal_parity "an instance variable left uninitialized of a root type" bench/fixtures/compile_uninitialized_ivar_refused.iyi
refusal_parity "a union a free variable writes of a type no union holds" bench/fixtures/compile_free_union_local_refused.iyi
refusal_parity "a restricted default that never returns" bench/fixtures/compile_raising_default_refused.iyi
refusal_parity "a private name in the union of a default that never returns" bench/fixtures/compile_private_raising_default_refused.iyi
refusal_parity "a default value its restriction with a private name does not take" bench/fixtures/compile_private_default_value_refused.iyi
refusal_parity "a number default of a restriction a typeof is written in" bench/fixtures/compile_typeof_default_refused.iyi
refusal_parity "a typeof in the signature of a def typed without a call" bench/fixtures/compile_typeof_restriction_refused.iyi
refusal_parity "a splat's member of another number type" bench/fixtures/compile_splat_literal_refused.iyi
refusal_parity "another class for a generic module's self" bench/fixtures/compile_module_self_refused.iyi
# 8d. An instance variable whose assignments no hosted guess reads: a block's parameter, a parameter with no type and no
# default, a tuple of one, a proc literal with no return type, a block in an assignment's value, one value for two.
refusal_parity "an instance variable assigned a block parameter" bench/fixtures/compile_ivar_block_param_refused.iyi --prelude=empty
refusal_parity "an instance variable assigned in a block in an assignment's value" bench/fixtures/compile_ivar_block_value_refused.iyi --prelude=empty
refusal_parity "an instance variable assigned a parameter with no type" bench/fixtures/compile_ivar_untyped_param_refused.iyi --prelude=empty
refusal_parity "an instance variable assigned a parameter whose default value no guess reads" bench/fixtures/compile_ivar_default_param_refused.iyi --prelude=empty
refusal_parity "an instance variable assigned a tuple of a parameter with no type" bench/fixtures/compile_ivar_tuple_refused.iyi --prelude=empty
refusal_parity "an instance variable assigned a proc literal with no return type" bench/fixtures/compile_ivar_proc_refused.iyi --prelude=empty
refusal_parity "two instance variables assigned one value that is no tuple" bench/fixtures/compile_ivar_multi_refused.iyi
# 8e. What hosted's guess pass refuses whether or not the code runs: a class variable a top-level def assigns, an instance
# variable a class method assigns, a class variable assigned in another's assignment, and a cast to a type no variable holds.
refusal_parity "a class variable assigned in a top-level def" bench/fixtures/compile_toplevel_def_cvar_refused.iyi --prelude=empty
refusal_parity "an instance variable assigned in a class method" bench/fixtures/compile_class_method_ivar_refused.iyi --prelude=empty
refusal_parity "an instance variable assigned in a class method defined at the top level" bench/fixtures/compile_toplevel_receiver_def_ivar_refused.iyi --prelude=empty
refusal_parity "a class variable assigned in another class variable's value" bench/fixtures/compile_cvar_nested_value_refused.iyi --prelude=empty
refusal_parity "an instance variable assigned a cast to Object" bench/fixtures/compile_ivar_cast_object_refused.iyi --prelude=empty
refusal_parity "an instance variable assigned a cast to a union with Object" bench/fixtures/compile_ivar_cast_union_refused.iyi --prelude=empty
refusal_parity "an instance variable assigned an array of Object" bench/fixtures/compile_ivar_array_of_object_refused.iyi --prelude=empty
refusal_parity "an instance variable assigned an element of a tuple variable" bench/fixtures/compile_ivar_tuple_index_refused.iyi --prelude=empty
refusal_parity "an instance variable assigned a call on a constant" bench/fixtures/compile_ivar_constant_call_refused.iyi --prelude=empty
refusal_parity "a class variable assigned the value of an assignment to another" bench/fixtures/compile_cvar_opassign_refused.iyi --prelude=empty
refusal_parity "a class variable assigned in the value of a typed one" bench/fixtures/compile_cvar_typed_value_refused.iyi --prelude=empty
refusal_parity "an instance variable read in a class method" bench/fixtures/compile_class_method_ivar_read_refused.iyi --prelude=empty
refusal_parity "a trait with an associated type named bare is no instance variable's type" bench/fixtures/compile_trait_ivar_refused.iyi --prelude=empty
refusal_parity "a trait with an associated type named bare is no union member of an instance variable's type" bench/fixtures/compile_trait_nilable_ivar_refused.iyi --prelude=empty
refusal_parity "a trait with an associated type named bare is no union member of a variable's type" bench/fixtures/compile_trait_union_refused.iyi --prelude=empty
refusal_parity "a trait with an associated type named bare is no element type of an array literal" bench/fixtures/compile_trait_array_refused.iyi --prelude=empty
refusal_parity "a captured block whose type its call needs, ending in a call nothing answers" bench/fixtures/compile_untyped_block_refused.iyi
# 8d. A union holding a type that cannot be stored (Object, Reference, Value, a generic with no arguments) is refused where
# it is written: an alias, a local's declared type, an instance variable's, a return type, a nilable.
refusal_parity "an alias of a union holding Object" bench/fixtures/compile_union_object_alias_refused.iyi --prelude=empty
refusal_parity "an alias of a union holding a generic with no arguments" bench/fixtures/compile_union_generic_alias_refused.iyi --prelude=empty
refusal_parity "a local declared a union holding Reference" bench/fixtures/compile_union_object_local_refused.iyi --prelude=empty
refusal_parity "a local declared nilable Value" bench/fixtures/compile_union_object_nilable_refused.iyi --prelude=empty
refusal_parity "an instance variable declared a union holding Object" bench/fixtures/compile_union_object_ivar_refused.iyi --prelude=empty
refusal_parity "a return type that is a union holding Object" bench/fixtures/compile_union_object_return_refused.iyi --prelude=empty
# 8g. Sentences that name the cause as hosted does: `next` in a proc literal, an initializer's joined types, a require that finds
# no file, an ambiguous implicit cast of a value that is no literal.
refusal_parity "next in a proc literal" bench/fixtures/compile_next_proc_refused.iyi --prelude=empty
# A call with an argument that never returns is untyped for hosted, a string interpolation holding such a part is a String (T20Batch).
refusal_parity "a block ending with a call that has an argument that never returns" bench/fixtures/compile_noreturn_block_refused.iyi
# Programs the shipped compiler refuses that the port built: an argument no built-in generic holds, also in an alias; the
# same from the `new` an alias of the program's generic calls; a macro that resolves one; a declaration a macro's `defer`
# covers; a name two files of one unit import from two modules, and what the unit's second file does not reach.
for unstored in new pointer_alias proc_ivar union_argument; do
  refusal_parity "an argument that cannot be stored ($unstored)" "bench/fixtures/compile_unstored_${unstored}_refused.iyi"
done
refusal_parity "a bare generic in a macro's union" bench/fixtures/compile_macro_union_generic_refused.iyi
refusal_parity "a macro's Pointer of an abstract root" bench/fixtures/compile_macro_pointer_refused.iyi
refusal_parity "a def after a macro's defer" bench/fixtures/compile_macro_defer_def_refused.iyi
refusal_parity "a def after a macro site's defer" bench/fixtures/compile_macro_defer_site_refused.iyi
macro_defer_after_port() {
  prelude_port macro_defer_after "$REPO/bench/fixtures" compile_macro_defer_after_ok.iyi
}
if prelude_shipped macro_defer_after "$REPO/bench/fixtures" compile_macro_defer_after_ok.iyi && macro_defer_after_port; then
  echo "  compile_macro_defer_after_ok: identical stdout"
else
  echo "  FAIL: what a macro's defer does not cover is refused or differs: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
macro_defer_scope_port() {
  prelude_port macro_defer_scope "$REPO/bench/fixtures" compile_macro_defer_scope.iyi
}
if prelude_shipped macro_defer_scope "$REPO/bench/fixtures" compile_macro_defer_scope.iyi && macro_defer_scope_port; then
  echo "  compile_macro_defer_scope: identical stdout"
else
  echo "  FAIL: where a macro call's defer runs differs: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
TF_DIR="$REPO/bench/fixtures/compile_unit_two_files_refused"
TFP_DIR="$REPO/bench/fixtures/compile_unit_two_files_param_refused"
unit_two_files_port() {
  refusal_port two_files "$TF_DIR" main.iyi prelude && refusal_port two_files_wall "$TF_DIR" wall.iyi prelude \
    && refusal_port two_files_param "$TFP_DIR" main.iyi prelude
}
# Of the last two 0.22.0's sentence is asked: the hosted compiler names the first for another reason and builds the second.
for row in two_files_wall:Tally two_files_param:Coin; do
  printf '`Shop::%s` is not imported here — it is in the program only because some other file imported it. Add an import in this file, or have a module this file imports re-export it with `pub import` (SPEC.md R-1)\n' "${row#*:}" > "$WORK/msg_cr_${row%:*}.txt"
done
if refusal_shipped two_files "$TF_DIR" main.iyi prelude && unit_two_files_port; then
  echo "  compile_unit_two_files: refused, the first with the shipped compiler's message and the others with 0.22.0's"
  refusals=$((refusals + 3))
else
  echo "  FAIL: two files of one unit diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"
refusal_parity "a call holding an interpolation with a part that never returns is typed" bench/fixtures/compile_noreturn_interp_refused.iyi
refusal_parity "a method of NoReturn.class" bench/fixtures/compile_noreturn_class_refused.iyi
refusal_parity "an initializer of another type, joined to the declared nilable" bench/fixtures/compile_ivar_union_refused.iyi --prelude=empty
refusal_parity "a require that finds no file" bench/fixtures/compile_require_missing_refused.iyi --prelude=empty
refusal_parity "an implicit cast of a value that is no literal matches several overloads" bench/fixtures/compile_ambiguous_value_refused.iyi --prelude=empty
refusal_parity "a number the class's def and the file's take as different types" bench/fixtures/compile_ambiguous_scope_refused.iyi
refusal_parity "include of a class" bench/fixtures/compile_include_class_refused.iyi --prelude=empty
refusal_parity "include of an enum" bench/fixtures/compile_include_enum_refused.iyi --prelude=empty
refusal_parity "a module that includes itself" bench/fixtures/compile_include_self_refused.iyi --prelude=empty
refusal_parity "a C struct field assigned another type" bench/fixtures/compile_cfield_unsafe_refused.iyi --prelude=empty
# 8h. A call's refusal names the argument and the receiver as hosted names them: a named argument by its name, a call on a
# virtual type by the first type that cannot take it, a typedef and a constant's proc literal by what hosted calls them.
refusal_parity "a named argument that disagrees with a free variable's type" bench/fixtures/compile_named_free_refused.iyi --prelude=empty
refusal_parity "a named argument no overload takes, beside an overload its name does not fit" bench/fixtures/compile_named_overload_refused.iyi --prelude=empty
refusal_parity "an integer literal past the type a free variable is bound to" bench/fixtures/compile_named_range_refused.iyi --prelude=empty
refusal_parity "a call on the virtual type of a class that can be built" bench/fixtures/compile_virtual_concrete_refused.iyi --prelude=empty
refusal_parity "a call on the virtual type of an abstract class" bench/fixtures/compile_virtual_abstract_refused.iyi --prelude=empty
refusal_parity "a class method called on the virtual type of an abstract class" bench/fixtures/compile_virtual_meta_refused.iyi --prelude=empty
refusal_parity "new on a typedef's name" bench/fixtures/compile_typedef_new_refused.iyi --prelude=empty
refusal_parity "a method no def answers on a value of a typedef" bench/fixtures/compile_typedef_value_refused.iyi --prelude=empty
refusal_parity "previous_def in a constant's proc literal" bench/fixtures/compile_previous_def_const_refused.iyi --prelude=empty
refusal_parity "new of a generic class by its bare name" bench/fixtures/compile_generic_new_refused.iyi --prelude=empty
refusal_parity "an instance variable read of a type that has none" bench/fixtures/compile_ivar_read_refused.iyi --prelude=empty
refusal_parity "a selective import of a name the module does not declare" bench/fixtures/compile_import_absent_refused.iyi --prelude=empty
# 8i. Several defs that do not type: hosted prints one error per def, the first and then the others as `Error:` lines, and
# their count; the port's refusal carries the same lines, and says what a def said once.
probe_errors_lines() {
  # The lines of the errors a build said: hosted's `Error:` lines and count, or the port's first message (after its phase) and
  # the lines of that kind that follow it.
  if [ "$1" = hosted ]; then
    sed 's/\x1b\[[0-9;]*m//g' "$2" | grep -E '^(Error: |[0-9]+ errors, one per definition)'
  else
    sed -n '/^iyi-compile-native: /,$p' "$2" | sed '1s/^iyi-compile-native: [a-z]*: /Error: /' | grep -E '^(Error: |[0-9]+ errors, one per definition)'
  fi
}
probe_errors_parity() {
  local label="$1" fixture="$2" shipped_rc=0 selfhost_rc=0
  rm -f "$WORK/refused$EXE"
  "$IYI" build --prelude=empty -o "$WORK_NATIVE/shipped_refused$EXE" "$REPO_NATIVE/$fixture" > "$WORK/shipped_refused.log" 2>&1 || shipped_rc=$?
  port_compile "$WORK_NATIVE/refused$EXE" "$REPO_NATIVE/$fixture" > "$WORK/selfhost_refused.log" 2>&1 || selfhost_rc=$?
  probe_errors_lines hosted "$WORK/shipped_refused.log" > "$WORK/probe_hosted.txt"
  probe_errors_lines port "$WORK/selfhost_refused.log" > "$WORK/probe_port.txt"
  if [ "$selfhost_rc" -eq 1 ] && [ "$shipped_rc" -eq 1 ] && [ ! -e "$WORK/refused$EXE" ] && [ -s "$WORK/probe_hosted.txt" ] && cmp -s "$WORK/probe_hosted.txt" "$WORK/probe_port.txt"; then
    echo "  properly refused: $label, the same errors in the same order ($(grep -c '^Error: ' "$WORK/probe_hosted.txt"))"
    refusals=$((refusals + 1))
  else
    echo "  FAIL: $label: pure iyi rc=$selfhost_rc, shipped rc=$shipped_rc"
    echo "    shipped:"; sed 's/^/      /' "$WORK/probe_hosted.txt"
    echo "    pure iyi:"; sed 's/^/      /' "$WORK/probe_port.txt"
    status=1
  fi
}
probe_errors_parity "three defs that do not type" bench/fixtures/compile_probe_errors_refused.iyi
probe_errors_parity "a def that does not type, called by another" bench/fixtures/compile_probe_errors_once_refused.iyi
probe_errors_parity "defs that call one that does not type" bench/fixtures/compile_probe_errors_called_refused.iyi
rm -f "$WORK/why"
for typings in refusal_typed_once_port refusal_typed_twice_port refusal_typed_apart_port refusal_spawn_port probe_loop_port probe_raise_port probe_many_port; do
  if "$typings"; then
    echo "  properly refused: $typings, hosted's errors ($(grep -c '^\[phase\] bodies: start' "$WORK/typings.log") typings)"
    refusals=$((refusals + 1))
  else
    echo "  FAIL: $typings: $(cat "$WORK/why" 2>/dev/null)"
    status=1
  fi
  rm -f "$WORK/why"
done
if [ "$HOST_ID" = linux-x86_64 ] && [ -x /usr/bin/time ]; then
  if probe_memory_port; then
    echo "  properly refused: two typings in $(tail -n 1 "$WORK/probe_memory_late.peak") KB, one in $(tail -n 1 "$WORK/probe_memory_plain.peak") KB"
  else
    echo "  FAIL: probe_memory_port: $(cat "$WORK/why" 2>/dev/null)"
    status=1
  fi
  rm -f "$WORK/why"
else
  host_limited "selfhost_compile: the memory of a program typed twice is read where GNU time is (linux-x86_64)"
fi
# A def's parameters without parentheses: the port's syntax error carries its own place, the sentence is hosted's.
def_parens_refused() {
  local rc=0
  rm -f "$WORK/parens$EXE"
  port_compile "$WORK_NATIVE/parens$EXE" "$REPO_NATIVE/bench/fixtures/compile_def_parens_refused.iyi" > "$WORK/parens.log" 2>&1 || rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$WORK/parens$EXE" ] && grep -q 'unexpected token: "y" (parentheses are mandatory for def parameters)' "$WORK/parens.log"
}
if def_parens_refused; then
  echo "  properly refused: a def's parameters without parentheses"
else
  echo "  FAIL: a def's parameters without parentheses were not refused as hosted refuses them"
  status=1
fi
# 8d-b. A StaticArray size past an Int32 in an alias nothing uses: hosted instantiates the type where it is written.
refusal_parity "an alias of a StaticArray sized past an Int32" bench/fixtures/compile_static_array_alias_big_refused.iyi --prelude=empty
refusal_parity "an alias of a StaticArray sized by a constant past an Int32" bench/fixtures/compile_static_array_alias_big_const_refused.iyi --prelude=empty
# 8d-c. A restriction naming a constant nothing defines, or written with typeof, is hosted's error for the call whether or
# not another overload would take it.
refusal_parity "a restriction that names an undefined constant, with a fallback overload" bench/fixtures/compile_restriction_undefined_refused.iyi --prelude=empty
refusal_parity "a restriction written with typeof, with a fallback overload" bench/fixtures/compile_restriction_typeof_refused.iyi --prelude=empty
# 8e. An instance variable only the code a macro writes into a def assigns: hosted's guess reads the def as written.
refusal_parity "an instance variable assigned only by a macro call in a def" bench/fixtures/compile_macro_ivar_call_refused.iyi --prelude=empty
refusal_parity "an instance variable assigned only by a macro site in a def" bench/fixtures/compile_macro_ivar_site_refused.iyi --prelude=empty
refusal_parity "an instance variable assigned only by a generic class's macro" bench/fixtures/compile_macro_ivar_generic_refused.iyi --prelude=empty
# 8e'. A class variable only the code a macro writes into a def assigns: the same guess, the same refusal.
refusal_parity "a class variable assigned only by a macro call in a def" bench/fixtures/compile_macro_cvar_call_refused.iyi --prelude=empty
refusal_parity "a class variable assigned only by a macro site in a def" bench/fixtures/compile_macro_cvar_site_refused.iyi --prelude=empty
refusal_parity "a class variable assigned only by a generic class's macro" bench/fixtures/compile_macro_cvar_generic_refused.iyi --prelude=empty
# A macro's number that has no value is refused where hosted refuses it, not answered.
refusal_parity "a macro's remainder by zero" bench/fixtures/compile_macro_number_zero_refused.iyi --prelude=empty
refusal_parity "a macro's integer past its kind" bench/fixtures/compile_macro_number_overflow_refused.iyi --prelude=empty

# 9. A file first required below the first code of a module header is read inside that module (hosted declares its types,
# methods and constants as the module's, `Mm::D`, and runs its code where the require is written): both compilers build
# require_header_first_refused and print the same (M, then Z).
header_body_first() {
  init_rank_shipped header_body_first "$REPO/bench/fixtures" require_header_first_refused.iyi && init_rank_is header_body_first M7Z \
    && init_rank_port header_body_first "$REPO/bench/fixtures" require_header_first_refused.iyi
}
if header_body_first; then
  echo "  require_header_first_refused: identical stdout ($(cat "$WORK/out_cr_header_body_first.txt")); a file first required in a module header's body is declared in that module"
else
  echo "  FAIL: a file first required in a module header's body diverged: $(cat "$WORK/why" 2>/dev/null)"
  status=1
fi
rm -f "$WORK/why"

# 10. A file first required by a macro in a class or module body, and again at the top level. Hosted refuses the program
# at the require (can't require inside type declarations: it reads a macro's expansion in a type with type_nest set), and
# so does the port, with the same bare sentence. Not counted in the refusal summary.
require_again_refused() {
  local rc=0
  rm -f "$WORK/again_$1$EXE"
  port_compile "$WORK_NATIVE/again_$1$EXE" "$REPO_NATIVE/bench/fixtures/compile_require_again_$1_refused.iyi" > "$WORK/again_$1.log" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] && [ ! -e "$WORK/again_$1$EXE" ] &&
    grep -q "^iyi-compile-native: declarations: can't require inside type declarations$" "$WORK/again_$1.log"
}
require_macro_call_refused() {
  local rc=0
  rm -f "$WORK/macro_call_type$EXE"
  port_compile "$WORK_NATIVE/macro_call_type$EXE" "$REPO_NATIVE/bench/fixtures/require_macro_call_type_refused.iyi" > "$WORK/macro_call_type.log" 2>&1 || rc=$?
  [ "$rc" -ne 0 ] && [ ! -e "$WORK/macro_call_type$EXE" ] &&
    grep -q "^iyi-compile-native: declarations: can't require inside type declarations$" "$WORK/macro_call_type.log"
}
if require_macro_call_refused; then
  echo "  properly refused: a require a macro call writes in a class body, with hosted's sentence"
else
  echo "  FAIL: a require a macro call writes in a class body was not refused with hosted's sentence"
  cat "$WORK/macro_call_type.log"
  status=1
fi
for body in class module; do
  if require_again_refused "$body"; then
    echo "  properly refused: a file first required in a $body body and again at the top level, with hosted's sentence"
  else
    echo "  FAIL: a file first required in a $body body and again at the top level was not refused with hosted's sentence"
    cat "$WORK/again_$body.log"
    status=1
  fi
done
echo "  Refusal summary: $refusals/9 malformed scenarios refused properly"

echo
echo "== 6. Guarded mutation proofs"
echo "  Build failures and crashes invalidate a proof; only observed semantic differences count."

# A check writes its reason here; mutate_compiler_source prints it after the verdict.

# Rebuilds the pure compiler from the sources as they are now.
rebuild_mutated_compile() {
  rm -f "$COMPILE"
  if ! build_tool mut_compiler; then
    cat "$WORK/mut_compiler.build.log" >&9
    return 2
  fi
}

# Rebuilds the pure compiler from the sources as they are now, then compiles the
# fixture and requires the program's exit code to equal the expected one.
check_compile_rc() {
  local fixture="$1" expected="$2" mut_rc=0
  rm -f "$WORK/mut_bin$EXE"
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  local build_rc=0
  port_compile "$WORK_NATIVE/mut_bin$EXE" "$(native_path "$fixture")" > "$WORK/mut_compile.log" 2>&1 || build_rc=$?
  # Without the import the declarations pass still reads diamond_a.iyi (top_level.iyi load_file), but the loader never
  # resolved it, so its code is never built: the link refuses the call by name where the shipped compiler builds the
  # program (each native linker words the rest of the line its own way).
  if [ "$build_rc" -eq 1 ] && [ "${_PM_ARMED:-0}" = 1 ] &&
     [ "$(basename "$fixture")" = compile_diamond.iyi ] && [ ! -e "$WORK/mut_bin$EXE" ]; then
    case "$(port_message "$WORK/mut_compile.log")" in
      "undefined symbol diamond_a_val, "* | "undefined symbol diamond_a_val: "*)
        set_why "missing diamond import was refused at link: $(port_message "$WORK/mut_compile.log")"
        return 1
        ;;
    esac
  fi
  if [ "$build_rc" -ne 0 ]; then
    echo "INVALID MUTANT: fixture compilation exited $build_rc" >&2
    cat "$WORK/mut_compile.log" >&2
    return 2
  fi
  if [ ! -x "$WORK/mut_bin$EXE" ]; then
    echo "INVALID MUTANT: compiler wrote no executable" >&2
    return 2
  fi
  "$WORK/mut_bin$EXE" >"$WORK/mut_bin.run.log" 2>&1 || mut_rc=$?
  if [ "$mut_rc" -ge 128 ]; then cat "$WORK/mut_bin.run.log" >&2; return 2; fi
  if [ "$mut_rc" -eq "$expected" ]; then
    return 0
  fi
  set_why "the mutated program exits $mut_rc for $(basename "$fixture"), not $expected"
  return 1
}

# check_compile_rc for compile_trait_generic_ok: the mutants of the lookups that read `Coll(Int32)` refuse the fixture
# ("Coll is not a generic type, it's a generic trait"), which is the difference the proof looks for.
check_trait_generic_ok() {
  local build_rc=0 mut_rc=0
  rm -f "$WORK/mut_bin$EXE"
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  port_compile "$WORK_NATIVE/mut_bin$EXE" "$(native_path "$1")" > "$WORK/mut_compile.log" 2>&1 || build_rc=$?
  if [ "$build_rc" -ne 0 ]; then
    if [ "$build_rc" -eq 1 ] && [ "${_PM_ARMED:-0}" = 1 ] && [ "$(port_message "$WORK/mut_compile.log")" = "Coll is not a generic type, it's a generic trait" ]; then
      set_why "the fixture is refused: $(port_message "$WORK/mut_compile.log")"
      return 1
    fi
    echo "INVALID MUTANT: fixture compilation exited $build_rc" >&2
    cat "$WORK/mut_compile.log" >&2
    return 2
  fi
  "$WORK/mut_bin$EXE" > "$WORK/mut_bin.run.log" 2>&1 || mut_rc=$?
  if [ "$mut_rc" -ge 128 ]; then cat "$WORK/mut_bin.run.log" >&2; return 2; fi
  [ "$mut_rc" -eq 30 ] && return 0
  set_why "the mutated program exits $mut_rc for $(basename "$1"), not 30"
  return 1
}

# Compiles the (mutated) fixture with the already built compiler and requires the
# program's exit code to equal the expected one.
check_fixture_rc() {
  local fixture="$1" expected="$2" mut_rc=0
  rm -f "$WORK/mut_bin_fx$EXE"
  local build_rc=0
  port_compile "$WORK_NATIVE/mut_bin_fx$EXE" "$(native_path "$fixture")" > "$WORK/mut_fx_compile.log" 2>&1 || build_rc=$?
  if [ "$build_rc" -ne 0 ]; then
    echo "INVALID MUTANT: fixture compilation exited $build_rc" >&2
    cat "$WORK/mut_fx_compile.log" >&2
    return 2
  fi
  if [ ! -x "$WORK/mut_bin_fx$EXE" ]; then
    echo "INVALID MUTANT: compiler wrote no executable" >&2
    return 2
  fi
  "$WORK/mut_bin_fx$EXE" >"$WORK/mut_bin_fx.run.log" 2>&1 || mut_rc=$?
  if [ "$mut_rc" -ge 128 ]; then cat "$WORK/mut_bin_fx.run.log" >&2; return 2; fi
  if [ "$mut_rc" -eq "$expected" ]; then
    return 0
  fi
  set_why "the mutated $(basename "$fixture") exits $mut_rc, not $expected"
  return 1
}

# Rebuilds the pure compiler from the mutated source, then compiles the fixture
# under the search roots and requires the program's exit code to equal 11.
check_search_rc() {
  local fixture="$1" expected="$2" mut_rc=0
  rm -f "$WORK/mut_bin_search$EXE"
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  local build_rc=0
  IYI_PATH="$SEARCH_PATH" port_compile "$WORK_NATIVE/mut_bin_search$EXE" "$(native_path "$fixture")" > "$WORK/mut_search_compile.log" 2>&1 || build_rc=$?
  if [ "$build_rc" -ne 0 ]; then
    echo "INVALID MUTANT: search fixture compilation exited $build_rc" >&2
    cat "$WORK/mut_search_compile.log" >&2
    return 2
  fi
  if [ ! -x "$WORK/mut_bin_search$EXE" ]; then
    echo "INVALID MUTANT: compiler wrote no executable" >&2
    return 2
  fi
  "$WORK/mut_bin_search$EXE" >"$WORK/mut_bin_search.run.log" 2>&1 || mut_rc=$?
  if [ "$mut_rc" -ge 128 ]; then cat "$WORK/mut_bin_search.run.log" >&2; return 2; fi
  if [ "$mut_rc" -eq "$expected" ]; then
    return 0
  fi
  set_why "the mutated program takes the other search root: exits $mut_rc, not $expected"
  return 1
}

# Rebuilds the pure compiler from the mutated source, compiles the fixture and
# requires its stdout to equal the oracle file.
check_compiler_stdout() {
  local fixture="$1" oracle="$2"
  local mut_rc=0
  rm -f "$WORK/mut_bin_cout$EXE"
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  if ! port_compile "$WORK_NATIVE/mut_bin_cout$EXE" "$(native_path "$fixture")" > "$WORK/mut_cout_compile.log" 2>&1; then
    echo "INVALID MUTANT: fixture compilation failed" >&2
    cat "$WORK/mut_cout_compile.log" >&2
    return 2
  fi
  if [ ! -x "$WORK/mut_bin_cout$EXE" ]; then
    echo "INVALID MUTANT: compiler wrote no executable" >&2
    return 2
  fi
  "$WORK/mut_bin_cout$EXE" > "$WORK/mut_cout.txt" 2>"$WORK/mut_cout.err" || mut_rc=$?
  if [ "$mut_rc" -ge 128 ]; then cat "$WORK/mut_cout.err" >&2; return 2; fi
  if cmp -s "$WORK/mut_cout.txt" "$oracle"; then
    return 0
  fi
  set_why "the mutated program's stdout differs from the shipped compiler's for $(basename "$fixture")"
  return 1
}

# check_compiler_stdout, except that a mutated compiler which refuses the fixture is caught too: hosted builds it, so a
# loader that exits on it (an import cycle, a file it cannot find) is the change the mutation makes.
check_compiler_stdout_or_refusal() {
  local fixture="$1" oracle="$2" build_rc=0
  rm -f "$WORK/mut_bin_cout$EXE"
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  port_compile "$WORK_NATIVE/mut_bin_cout$EXE" "$(native_path "$fixture")" > "$WORK/mut_cout_compile.log" 2>&1 || build_rc=$?
  if [ "$build_rc" -ne 0 ]; then
    if [ "$build_rc" -eq 1 ] && [ "${_PM_ARMED:-0}" = 1 ] && [ ! -e "$WORK/mut_bin_cout$EXE" ] &&
       [ -n "$(port_message "$WORK/mut_cout_compile.log")" ]; then
      set_why "the mutated compiler refuses $(basename "$fixture"), which the shipped compiler builds: $(port_message "$WORK/mut_cout_compile.log")"
      return 1
    fi
    echo "INVALID MUTANT: fixture compilation failed" >&2
    cat "$WORK/mut_cout_compile.log" >&2
    return 2
  fi
  if [ ! -x "$WORK/mut_bin_cout$EXE" ]; then
    echo "INVALID MUTANT: compiler wrote no executable" >&2
    return 2
  fi
  local mut_rc=0
  "$WORK/mut_bin_cout$EXE" > "$WORK/mut_cout.txt" 2>"$WORK/mut_cout.err" || mut_rc=$?
  if [ "$mut_rc" -ge 128 ]; then cat "$WORK/mut_cout.err" >&2; return 2; fi
  if cmp -s "$WORK/mut_cout.txt" "$oracle"; then
    return 0
  fi
  set_why "the mutated program's stdout differs from the shipped compiler's for $(basename "$fixture")"
  return 1
}

# Compiles the (mutated) fixture and requires its stdout to equal the stdout the
# shipped compiler's binary printed for the unmutated fixture.
check_stdout_parity() {
  local fixture="$1" oracle="$2"
  local mut_rc=0
  rm -f "$WORK/mut_bin_out$EXE"
  if ! port_compile "$WORK_NATIVE/mut_bin_out$EXE" "$(native_path "$fixture")" > "$WORK/mut_out_compile.log" 2>&1; then
    echo "INVALID MUTANT: fixture compilation failed" >&2
    cat "$WORK/mut_out_compile.log" >&2
    return 2
  fi
  [ -x "$WORK/mut_bin_out$EXE" ] || { echo "INVALID MUTANT: compiler wrote no executable" >&2; return 2; }
  "$WORK/mut_bin_out$EXE" > "$WORK/mut_stdout.txt" 2>"$WORK/mut_stdout.err" || mut_rc=$?
  if [ "$mut_rc" -ge 128 ]; then cat "$WORK/mut_stdout.err" >&2; return 2; fi
  if cmp -s "$WORK/mut_stdout.txt" "$oracle"; then
    return 0
  fi
  set_why "the mutated $(basename "$fixture") prints a different stdout"
  return 1
}

# The fixture must be refused with its expected message (exit 1, no executable); the check passes (not caught) when
# it is. The rescue and ensure refusals are located: their source line is named too.
check_refusal() {
  local fixture="$1" rc=0 alternate="" expected="" site="" message
  rm -f "$WORK/mut_refusal$EXE"
  port_compile "$WORK_NATIVE/mut_refusal$EXE" "$(native_path "$fixture")" "${@:2}" > "$WORK/mut_refusal.log" 2>&1 || rc=$?
  if [ "$rc" -eq 0 ] && [ -x "$WORK/mut_refusal$EXE" ]; then
    set_why "the compiler accepts the fixture"
    return 1
  fi
  case "$(basename "$fixture")" in
    compile_rescue_refused.iyi)
      site='compile_rescue_refused\.iyi:4:'
      expected="iyi has no exceptions to rescue: an error is a value the caller handles (SPEC.md III.1), and a panic is caught at a task boundary (III.1.4), never here - this \`rescue\` would not run. Return the error, or read the task's \`value\`"
      alternate='iyi has no `ensure`: a panic unwinds by registry and skips it (SPEC.md III.1.4). Write `defer`, which runs on return, on `!` and on a panic'
      ;;
    cg_raise.iyi)
      site='cg_raise\.iyi:7:'
      expected='iyi has no `ensure`: a panic unwinds by registry and skips it (SPEC.md III.1.4). Write `defer`, which runs on return, on `!` and on a panic'
      ;;
    compile_generic_guess_refused.iyi)
      expected="can't infer the type of instance variable '@value' of GuessIncluder"
      ;;
    compile_forall_unbound_refused.iyi)
      expected="undefined constant T"
      ;;
    compile_const_noreturn_refused.iyi)
      expected="constant CompileConstNoreturnRefused::LIMIT has illegal type NoReturn"
      ;;
    compile_unit_reach_refused.iyi)
      expected='reaches `DROPPED : Set(String)` (not Share) through `Gate#answer` → `DROPPED.includes?`'
      ;;
    compile_export_untyped_refused.iyi)
      expected="\`total\` is exported and does not say what it returns"
      ;;
    compile_extern_positional_refused.iyi)
      expected="Extern annotation can't have positional arguments, only named arguments: 'union'"
      ;;
    compile_extern_unknown_refused.iyi)
      expected="unknown Extern named argument, valid arguments are: 'union'"
      ;;
    compile_extern_union_refused.iyi)
      expected="Extern 'union' annotation must be a boolean, not NumberLiteral"
      ;;
    compile_toplevel_self_refused.iyi)
      expected="there's no self in this scope"
      ;;
    compile_generic_nested_new_refused.iyi)
      expected="wrong number of arguments for 'Holder(Int32).new' (given 0, expected 1)"
      ;;
    compile_enum_reopen.iyi | compile_enum_reopen_macro.iyi)
      expected="can't reopen enum and add more constants to it"
      ;;
    compile_enum_base.iyi)
      expected="enum Color's base type is UInt8, not Int32"
      ;;
    compile_proc_covariant_refused.iyi)
      expected="type must be Proc(Animal), not Proc(Dog)"
      ;;
    compile_module_initialize_refused.iyi)
      expected="wrong number of arguments for 'Kid#initialize' (given 1, expected 2)"
      ;;
    compile_named_member_refused.iyi)
      expected="expected argument 'second' to 'pair' to be Int32, not String"
      ;;
    compile_call_modifier_refused.iyi)
      expected="can't apply visibility modifier"
      ;;
    compile_generic_self_refused.iyi)
      expected="there's no self in this scope"
      ;;
    compile_unbound_return_refused.iyi)
      expected="undefined constant V"
      ;;
    compile_block_underscore_refused.iyi)
      expected="can't use underscore as generic type argument"
      ;;
    compile_proc_self_assign_refused.iyi)
      expected="expression has no effect"
      ;;
    compile_proc_declares_refused.iyi)
      expected="declaring the type of an instance variable must be done at the class level"
      ;;
    compile_proc_metaclass_ivar_refused.iyi)
      expected="@instance_vars are not yet allowed in metaclasses: use @@class_vars instead"
      ;;
    compile_argument_count_refused.iyi)
      expected="wrong number of type vars for Box(T) (given 2, expected 1)"
      ;;
    compile_super_initialize_refused.iyi)
      expected="expected argument #1 to 'Shelf#initialize' to be String, not Int32"
      ;;
    compile_module_object_refused.iyi)
      expected="type must be CompileModuleObjectRefused::Two(Int32).class, not CompileModuleObjectRefused::One(Int32).class"
      ;;
    compile_required_import_refused.iyi)
      expected="\`CompileRequiredImportRefused::Inventory\` is not imported here — it is in the program only because some other file imported it. Add an import in this file, or have a module this file imports re-export it with \`pub import\` (SPEC.md R-1)"
      ;;
    compile_unsized_overload_refused.iyi)
      expected="recursive struct G(M) detected"
      ;;
    compile_typed_generic_pointer_refused.iyi)
      expected="a proc pointer on this receiver is not ported yet: new"
      ;;
    compile_root_variable_refused.iyi)
      expected="can't use Object as the type of a variable yet, use a more specific type"
      ;;
    compile_splat_literal_refused.iyi)
      expected="expected argument #1 to 'wide' to be Int64, not Int32"
      ;;
    compile_module_self_refused.iyi)
      expected="no overload matches 'Left#same' with type Right"
      ;;
    compile_enum_alias_refused.iyi | compile_enum_alias_named_refused.iyi)
      expected="enum base type must be an integer type"
      ;;
    compile_toplevel_def_cvar_refused.iyi)
      expected="can't use class variables at the top level"
      ;;
    compile_class_method_ivar_refused.iyi | compile_toplevel_receiver_def_ivar_refused.iyi)
      expected="@instance_vars are not yet allowed in metaclasses: use @@class_vars instead"
      ;;
    compile_cvar_nested_value_refused.iyi)
      expected="class variable '@@x' of K is not nilable (it's Int32) so it must have an initializer"
      ;;
    compile_ivar_cast_object_refused.iyi)
      expected="can't use Object as the type of instance variable '@v' of K, use a more specific type"
      ;;
    compile_ivar_cast_union_refused.iyi)
      expected="can't use Object in unions yet, use a more specific type"
      ;;
    compile_ivar_array_of_object_refused.iyi)
      expected="can't use Object as the type of instance variable '@v' of K, use a more specific type"
      ;;
    compile_ivar_tuple_index_refused.iyi | compile_ivar_constant_call_refused.iyi)
      expected="can't infer the type of instance variable '@v' of K"
      ;;
    compile_cvar_opassign_refused.iyi)
      expected="can't infer the type of class variable '@@y' of K"
      ;;
    compile_cvar_typed_value_refused.iyi)
      expected="can't infer the type of class variable '@@x' of K"
      ;;
    compile_class_method_ivar_read_refused.iyi)
      expected="@instance_vars are not yet allowed in metaclasses: use @@class_vars instead"
      ;;
    compile_restriction_undefined_refused.iyi)
      expected="undefined constant Misspelled"
      ;;
    compile_restriction_typeof_refused.iyi)
      expected="can't use typeof in type restrictions"
      ;;
    compile_static_array_alias_big_refused.iyi | compile_static_array_alias_big_const_refused.iyi)
      expected="can't instantiate StaticArray(T, N) with N = 5000000000 (N must be an integer)"
      ;;
    compile_union_object_alias_refused.iyi | compile_union_object_ivar_refused.iyi | compile_union_object_return_refused.iyi)
      expected="can't use Object in unions yet, use a more specific type"
      ;;
    compile_unstored_union_argument_refused.iyi)
      expected="can't use Box(T) as a generic type argument yet, use a more specific type"
      ;;
    compile_unstored_new_refused.iyi)
      expected="can't use Float as generic type argument yet, use a more specific type"
      ;;
    compile_unstored_pointer_alias_refused.iyi | compile_macro_pointer_refused.iyi)
      expected="can't use Float as a generic type argument yet, use a more specific type"
      ;;
    compile_unstored_proc_ivar_refused.iyi)
      expected="can't use Float as proc argument yet, use a more specific type"
      ;;
    compile_macro_union_generic_refused.iyi)
      expected="can't use Crate(T) as a generic type argument yet, use a more specific type"
      ;;
    compile_macro_defer_def_refused.iyi | compile_macro_defer_site_refused.iyi)
      expected="can't declare def dynamically"
      ;;
    compile_union_generic_alias_refused.iyi)
      expected="can't use Pointer(T) in unions yet, use a more specific type"
      ;;
    compile_union_object_local_refused.iyi)
      expected="can't use Reference in unions yet, use a more specific type"
      ;;
    compile_union_object_nilable_refused.iyi)
      expected="can't use Value in unions yet, use a more specific type"
      ;;
    compile_macro_ivar_call_refused.iyi | compile_macro_ivar_site_refused.iyi)
      expected="can't infer the type of instance variable '@x' of Holder"
      ;;
    compile_macro_ivar_generic_refused.iyi)
      expected="can't infer the type of instance variable '@x' of Holder(Int32)"
      ;;
    compile_macro_cvar_call_refused.iyi | compile_macro_cvar_site_refused.iyi)
      expected="can't infer the type of class variable '@@x' of Holder"
      ;;
    compile_macro_cvar_generic_refused.iyi)
      expected="can't infer the type of class variable '@@x' of Holder(T)"
      ;;
    compile_next_proc_refused.iyi)
      expected="invalid next"
      ;;
    compile_noreturn_block_refused.iyi)
      expected="can't infer block return type, try to cast the block body with \`as\`: \`{ value.as(Int32) }\` writes down the type the block returns, which nothing else here says"
      ;;
    compile_noreturn_interp_refused.iyi)
      expected="expected argument #1 to 'Int32#+' to be Float64, Int32, Int64, UInt64 or UInt8, not Bool"
      ;;
    compile_noreturn_class_refused.iyi)
      expected="undefined method 'zork' for NoReturn.class"
      ;;
    compile_macro_number_zero_refused.iyi)
      expected="Division by 0"
      ;;
    compile_ivar_union_refused.iyi)
      expected="instance variable '@a' of K must be (Int32 | Nil), not (Int32 | String | Nil)"
      ;;
    compile_require_missing_refused.iyi)
      expected="can't find file './compile_require_missing_nothing_here' relative to '$REPO_NATIVE/bench/fixtures/compile_require_missing_refused.iyi'"
      ;;
    compile_ambiguous_value_refused.iyi)
      expected="ambiguous call, implicit cast of UInt32 matches all of Int64, UInt64, Float64"
      ;;
    compile_named_free_refused.iyi)
      expected="expected argument 'second' to 'pair' to be Int32, not String"
      ;;
    compile_named_overload_refused.iyi)
      expected="expected argument 'buffer_size' to 'Stream.new' to be Int32, not String"
      ;;
    compile_named_range_refused.iyi)
      expected="expected argument 'second' to 'pair' to be Int32, not Int64"
      ;;
    compile_virtual_concrete_refused.iyi)
      expected="expected argument #1 to 'B#a' to be Int32, not String"
      ;;
    compile_virtual_abstract_refused.iyi)
      expected="expected argument #1 to 'K#a' to be Int32, not String"
      ;;
    compile_virtual_meta_refused.iyi)
      expected="undefined method 'zzz' for K.class (compile-time type is B+.class)"
      ;;
    compile_typedef_value_refused.iyi)
      expected="undefined method 'zork' for LibNet::Handle"
      ;;
    compile_typedef_new_refused.iyi)
      expected="undefined method 'new' for LibNet::BufT.class"
      ;;
    compile_previous_def_const_refused.iyi)
      expected="there is no previous definition of 'const'"
      ;;
    compile_generic_new_refused.iyi)
      expected="\`Hold.new\` can't infer \`T\` from its arguments: write it, \`Hold(Int32).new\`"
      ;;
    compile_ivar_read_refused.iyi)
      expected="can't infer the type of instance variable '@n' of B"
      ;;
    compile_import_absent_refused.iyi)
      expected="CompileImportAbsent::Z has no \`zf\`: nothing by that name is declared in \`compile_import_absent/z\`, \`pub\` or not."
      ;;
    compile_include_class_refused.iyi)
      expected="Base is not a module, it's a class"
      ;;
    compile_include_enum_refused.iyi)
      expected="Color is not a module, it's a enum"
      ;;
    compile_include_self_refused.iyi)
      expected="cyclic include detected"
      ;;
    compile_cfield_unsafe_refused.iyi)
      expected="field 'count' of struct LibC::Pair has type Int32, not String"
      ;;
    compile_raise_norescue.iyi)
      expected="undefined method 'raise' for top-level"
      alternate="undefined method 'raisx' for top-level"
      ;;
    compile_restriction_conditional_refused.iyi)
      expected="instance variable '@a' of K must be Float64, not Int32"
      ;;
    compile_ivar_nil_default_refused.iyi)
      expected="instance variable @a of K was inferred to be Nil, but Nil alone provides no information"
      ;;
    compile_trait_ivar_refused.iyi)
      expected="can't use Coll as the type of an instance variable yet, use a more specific type"
      ;;
    compile_trait_nilable_ivar_refused.iyi | compile_trait_union_refused.iyi | compile_trait_array_refused.iyi)
      expected="can't use Coll in unions yet, use a more specific type"
      ;;
    compile_own_fun_nil_refused.iyi)
      expected="expected argument #1 to 'own_length' to be Pointer(UInt8), not Nil"
      ;;
    compile_ambiguous_dispatch_refused.iyi)
      expected="ambiguous call, implicit cast of 2_u8 matches all of Int64, Int32"
      ;;
    compile_own_fun_out_refused.iyi)
      expected="out can only be used with lib funs"
      ;;
    compile_proc_pointer_c_refused.iyi)
      expected="can't send closure to C function (closured vars: order)"
      ;;
    compile_closure_refused_again.iyi)
      expected="undefined method 'size' for Int32"
      ;;
    compile_untyped_block_refused.iyi)
      expected="can't infer block return type, try to cast the block body with \`as\`: \`{ value.as(Int32) }\` writes down the type the block returns, which nothing else here says"
      ;;
    compile_raising_default_refused.iyi)
      expected="can't restrict NoReturn to Int32"
      ;;
    compile_private_raising_default_refused.iyi)
      expected="private constant Main::Shelf::Inn referenced"
      ;;
    compile_typeof_restriction_refused.iyi)
      expected="can't use typeof in type restrictions"
      ;;
    compile_value_union_refused.iyi)
      expected="can't use Float as the type of a variable yet, use a more specific type"
      ;;
    compile_value_union_generic_refused.iyi)
      expected="can't declare variable of generic non-instantiated type Main::Box(T)"
      ;;
    compile_uninitialized_ivar_refused.iyi)
      expected="can't use Value as the type of an instance variable yet, use a more specific type"
      ;;
    compile_free_union_local_refused.iyi)
      expected="can't use Float in unions yet, use a more specific type"
      ;;
    *) echo "INVALID PROOF: unknown refusal fixture" >&2; return 2 ;;
  esac
  message=$(port_message "$WORK/mut_refusal.log")
  # The boundary's sentence goes on with advice, and starts with where the block is: what it reaches is the check.
  case "$(basename "$fixture"):$message" in compile_unit_reach_refused.iyi:*"$expected"*) message="$expected" ;; esac
  if [ "$rc" -ne 1 ] || [ -e "$WORK/mut_refusal$EXE" ] || { [ -n "$site" ] && ! grep -Eq "$site" "$WORK/mut_refusal.log"; }; then
    echo "INVALID MUTANT: unexpected refusal or crash" >&2
    cat "$WORK/mut_refusal.log" >&2
    return 2
  fi
  [ "$message" = "$expected" ] && return 0
  if [ -n "$alternate" ] && [ "$message" = "$alternate" ]; then
    set_why "the fixture is refused with the expected changed diagnostic"
    return 1
  fi
  if [ "${_PM_ARMED:-0}" = 1 ] && [ -n "$message" ]; then
    set_why "the fixture is refused with another message: $message"
    return 1
  fi
  echo "INVALID MUTANT: unexpected refusal or crash" >&2
  cat "$WORK/mut_refusal.log" >&2
  return 2
}

# Rebuilds the pure compiler from the sources as they are now, then requires it to refuse the fixture with its
# expected message. A mutation of compiler source must be built before a refusal check, or the check runs the clean
# binary and proves nothing.
check_refusal_rebuilt() {
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  check_refusal "$@"
}

# A mutation of a compiler source leaves the tool built from the mutated source, so rebuild it from the restored
# source before any later check uses it.
rebuild_clean_compile() {
  rm -f "$COMPILE"
  if [ -n "$CLEAN_TREE" ] && [ "$(mutation_tree_digest "$REPO/src")" = "$CLEAN_TREE" ] &&
     mutation_copy "$CLEAN_COMPILE" "$COMPILE" && chmod +x "$COMPILE"; then
    return 0
  fi
  if ! build_tool clean_compiler; then
    echo "  ERROR: could not rebuild the clean compiler after a mutation"
    cat "$WORK/clean_compiler.build.log"
    status=1
  fi
}

mutate_compiler_source() {
  if [ -n "${MUTATION_ONLY:-}" ] && ! [[ "$1" =~ $MUTATION_ONLY ]]; then echo "    only leaves: $1"; return 0; fi
  rm -f "$WORK/why"
  prove_mutation "$@" || status=1
  if [ -s "$WORK/why" ]; then
    echo "      verdict: $(cat "$WORK/why")"
  fi
  rm -f "$WORK/why"
  rebuild_clean_compile
}

# The declarations a block, a branch or a value holds are refused with the hosted sentences, and the ones a type body, a
# list, a parenthesis, a macro's expansion or a flag holds are built (compile_declarations_ok is also in the parity set).
check_dynamic_declarations() {
  local kind rc expected
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  rc=0
  rm -f "$WORK/dyn_ok$EXE"
  port_compile "$WORK_NATIVE/dyn_ok$EXE" "$REPO_NATIVE/bench/fixtures/compile_declarations_ok.iyi" > "$WORK/dyn_ok.log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ] || [ ! -x "$WORK/dyn_ok$EXE" ]; then
    set_why "compile_declarations_ok is refused: $(port_message "$WORK/dyn_ok.log")"
    return 1
  fi
  for kind in def class const include macro ivar cvar; do
    case "$kind" in
      def | macro) expected="can't declare def dynamically" ;;
      class) expected="can't declare class dynamically" ;;
      const) expected="can't declare constant dynamically" ;;
      include) expected="can't include dynamically" ;;
      ivar) expected="can't use instance variables at the top level" ;;
      cvar) expected="class variable '@@x' of K is not nilable (it's Int32) so it must have an initializer" ;;
    esac
    rm -f "$WORK/dyn_$kind$EXE"
    rc=0
    port_compile "$WORK_NATIVE/dyn_$kind$EXE" "$REPO_NATIVE/bench/fixtures/compile_dynamic_$kind.iyi" > "$WORK/dyn_$kind.log" 2>&1 || rc=$?
    if [ "$rc" -ne 1 ] || [ -e "$WORK/dyn_$kind$EXE" ] || [ "$(port_message "$WORK/dyn_$kind.log")" != "$expected" ]; then
      set_why "compile_dynamic_$kind is not refused with the hosted sentence"
      return 1
    fi
  done
  return 0
}

# An instance variable no hosted guess reads is refused, and one a written type gives a guess to is
# built (compile_ivar_guess_ok is also in the parity set).
check_ivar_guesses() {
  local kind rc
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  rc=0
  rm -f "$WORK/ivg_ok$EXE"
  port_compile "$WORK_NATIVE/ivg_ok$EXE" "$REPO_NATIVE/bench/fixtures/compile_ivar_guess_ok.iyi" > "$WORK/ivg_ok.log" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ] || [ ! -x "$WORK/ivg_ok$EXE" ]; then
    set_why "compile_ivar_guess_ok is refused: $(port_message "$WORK/ivg_ok.log")"
    return 1
  fi
  for kind in block_param block_value untyped_param default_param tuple proc multi; do
    rm -f "$WORK/ivg_$kind$EXE"
    rc=0
    port_compile "$WORK_NATIVE/ivg_$kind$EXE" "$REPO_NATIVE/bench/fixtures/compile_ivar_${kind}_refused.iyi" > "$WORK/ivg_$kind.log" 2>&1 || rc=$?
    if [ "$rc" -ne 1 ] || [ -e "$WORK/ivg_$kind$EXE" ] || [ "$(port_message "$WORK/ivg_$kind.log")" != "can't infer the type of instance variable '@v' of Svc" ]; then
      set_why "compile_ivar_${kind}_refused is not refused with the hosted sentence"
      return 1
    fi
  done
  return 0
}

# The clean compiler must pass every check a mutation below relies on, or a
# failure under mutation would be caught for the wrong reason.
clean_must_pass() {
  local label="$1"
  shift
  rm -f "$WORK/why"
  if "$@"; then
    echo "  clean baseline ok: $label"
  else
    echo "  ERROR: clean baseline fails for $label ($(cat "$WORK/why" 2>/dev/null)); a mutation of it would not count"
    baseline_ok=0
    status=1
  fi
}

baseline_ok=1
clean_must_pass "compile_arith expects 26" check_compile_rc "$REPO/bench/fixtures/compile_arith.iyi" 26
clean_must_pass "compile_top_level expects 42" check_compile_rc "$REPO/bench/fixtures/compile_top_level.iyi" 42
clean_must_pass "compile_search expects 11 under the search roots" check_search_rc "$REPO/bench/fixtures/compile_search.iyi" 11
clean_must_pass "compile_order prints the shipped order" check_compiler_stdout "$REPO/bench/fixtures/compile_order.iyi" "$WORK/out_cr_compile_order.txt"
clean_must_pass "compile_resolve_order expects 20 under the load order" check_compile_rc "$REPO/bench/fixtures/compile_resolve_order.iyi" 20
clean_must_pass "compile_diamond expects 52" check_compile_rc "$REPO/bench/fixtures/compile_diamond.iyi" 52
clean_must_pass "fixture arithmetic expects 26" check_fixture_rc "$REPO/bench/fixtures/compile_arith.iyi" 26
clean_must_pass "stdout fixture matches hosted" check_stdout_parity "$REPO/bench/fixtures/compile_stdout.iyi" "$WORK/oracle_stdout.txt"
clean_must_pass "a generated new's magic defaults are the def initialize's lines, as hosted" check_compiler_stdout "$REPO/bench/fixtures/compile_new_magic.iyi" "$WORK/out_cr_compile_new_magic.txt"
clean_must_pass "a class that includes generic modules runs their initialize and defaults, as hosted" check_compiler_stdout "$REPO/bench/fixtures/compile_generic_include.iyi" "$WORK/out_cr_compile_generic_include.txt"
clean_must_pass "a class variable a macro assigns that a written type or a guess declares is built, as hosted" check_compile_rc "$REPO/bench/fixtures/compile_macro_cvar_declared.iyi" 123
clean_must_pass "a macro of a generic module or class is found from the type that includes, extends or inherits an instance of it, as hosted" check_compiler_stdout "$REPO/bench/fixtures/compile_generic_module_macro.iyi" "$WORK/out_cr_compile_generic_module_macro.txt"
clean_must_pass "an alias named by an include, an extend or a superclass is the type it stands for, as hosted" check_compiler_stdout "$REPO/bench/fixtures/compile_alias_ancestor.iyi" "$WORK/out_cr_compile_alias_ancestor.txt"
clean_must_pass "a class holds its own nilable copy of the variable a module only an earlier initialize assigns, as hosted" check_compiler_stdout "$REPO/bench/fixtures/compile_include_nilable.iyi" "$WORK/out_cr_compile_include_nilable.txt"
clean_must_pass "a macro parameter's magic default is the macro call's lines, as hosted" check_compiler_stdout "$REPO/bench/fixtures/compile_macro_magic_default.iyi" "$WORK/out_cr_compile_macro_magic_default.txt"
clean_must_pass "a constant that is a path to a type is the type, as hosted" check_compiler_stdout "$REPO/bench/fixtures/compile_const_type_alias.iyi" "$WORK/out_cr_compile_const_type_alias.txt"
clean_must_pass "a string literal is an external parameter name, as hosted" check_compiler_stdout "$REPO/bench/fixtures/compile_param_string_name.iyi" "$WORK/out_cr_compile_param_string_name.txt"
clean_must_pass "responds_to? with no receiver asks self, as hosted" check_compiler_stdout "$REPO/bench/fixtures/compile_self_responds_to.iyi" "$WORK/out_cr_compile_self_responds_to.txt"
clean_must_pass "a free variable nothing names is never unbound, as hosted" check_compiler_stdout "$REPO/bench/fixtures/compile_forall_unused.iyi" "$WORK/out_cr_compile_forall_unused.txt"
clean_must_pass "rescue refusal" check_refusal "$REPO/bench/fixtures/compile_rescue_refused.iyi"
clean_must_pass "ensure refusal" check_refusal "$REPO/bench/fixtures/cg_raise.iyi"
clean_must_pass "raise refusal" check_refusal "$REPO/bench/fixtures/compile_raise_norescue.iyi"
clean_must_pass "a variable no guess gives a type, in an included generic module, is refused" check_refusal "$REPO/bench/fixtures/compile_generic_guess_refused.iyi"
clean_must_pass "a generic class refuses the no-argument new of an initialize reached through nested modules" check_refusal "$REPO/bench/fixtures/compile_generic_nested_new_refused.iyi"
clean_must_pass "a module's exported def that does not say what it returns is refused" check_refusal "$REPO/bench/fixtures/compile_export_untyped_refused.iyi"
clean_must_pass "a parallel unit that reaches a set every thread would share is refused" check_refusal "$REPO/bench/fixtures/compile_unit_reach_refused.iyi" --prelude
clean_must_pass "a call in a captured block that is typed again is refused" check_refusal "$REPO/bench/fixtures/compile_closure_refused_again.iyi" --prelude
clean_must_pass "nil is no pointer for a program's own fun" check_refusal "$REPO/bench/fixtures/compile_own_fun_nil_refused.iyi" --prelude
clean_must_pass "a number two defs of a dispatched call take is refused" check_refusal "$REPO/bench/fixtures/compile_ambiguous_dispatch_refused.iyi" --prelude
clean_must_pass "out is refused for a program's own fun" check_refusal "$REPO/bench/fixtures/compile_own_fun_out_refused.iyi" --prelude
clean_must_pass "a pointer to a method is not sent to C" check_refusal "$REPO/bench/fixtures/compile_proc_pointer_c_refused.iyi" --prelude
clean_must_pass "self in a top-level def is refused" check_refusal "$REPO/bench/fixtures/compile_toplevel_self_refused.iyi"
clean_must_pass "a free variable the body names and nothing binds is refused" check_refusal "$REPO/bench/fixtures/compile_forall_unbound_refused.iyi"
clean_must_pass "a parameter assigned in both branches of a condition takes no restriction" check_refusal "$REPO/bench/fixtures/compile_restriction_conditional_refused.iyi"
clean_must_pass "a parameter whose default is nil gives its variable the type Nil" check_refusal "$REPO/bench/fixtures/compile_ivar_nil_default_refused.iyi"
clean_must_pass "a positional argument of @[Extern] is refused" check_refusal "$REPO/bench/fixtures/compile_extern_positional_refused.iyi" --prelude
clean_must_pass "an unknown argument of @[Extern] is refused" check_refusal "$REPO/bench/fixtures/compile_extern_unknown_refused.iyi" --prelude
clean_must_pass "a union argument of @[Extern] that is no boolean is refused" check_refusal "$REPO/bench/fixtures/compile_extern_union_refused.iyi" --prelude
clean_must_pass "enum reopen refusal" check_refusal "$REPO/bench/fixtures/compile_enum_reopen.iyi"
clean_must_pass "enum reopen by a macro refusal" check_refusal "$REPO/bench/fixtures/compile_enum_reopen_macro.iyi"
clean_must_pass "enum reopen with another base type refusal" check_refusal "$REPO/bench/fixtures/compile_enum_base.iyi"
clean_must_pass "enum with an alias of a String as its base type refusal" check_refusal "$REPO/bench/fixtures/compile_enum_alias_refused.iyi"
clean_must_pass "enum with an alias of a namespaced Int32 as its base type refusal" check_refusal "$REPO/bench/fixtures/compile_enum_alias_named_refused.iyi"
clean_must_pass "a named argument past a member's type refusal" check_refusal "$REPO/bench/fixtures/compile_named_member_refused.iyi" --prelude
clean_must_pass "a visibility modifier before a call refusal" check_refusal "$REPO/bench/fixtures/compile_call_modifier_refused.iyi" --prelude
clean_must_pass "a proc of a subclass's result refusal" check_refusal "$REPO/bench/fixtures/compile_proc_covariant_refused.iyi" --prelude
clean_must_pass "self in a generic class's instance variable value refusal" check_refusal "$REPO/bench/fixtures/compile_generic_self_refused.iyi" --prelude
clean_must_pass "a block's parameter written _ refusal" check_refusal "$REPO/bench/fixtures/compile_block_underscore_refused.iyi" --prelude
clean_must_pass "an instance variable assigned itself in a proc refusal" check_refusal "$REPO/bench/fixtures/compile_proc_self_assign_refused.iyi" --prelude
clean_must_pass "an instance variable declared in a proc refusal" check_refusal "$REPO/bench/fixtures/compile_proc_declares_refused.iyi" --prelude
clean_must_pass "an instance variable in a proc of a class method refusal" check_refusal "$REPO/bench/fixtures/compile_proc_metaclass_ivar_refused.iyi" --prelude
clean_must_pass "a free variable only the return type names refusal" check_refusal "$REPO/bench/fixtures/compile_unbound_return_refused.iyi" --prelude
clean_must_pass "too many type arguments in a restriction refusal" check_refusal "$REPO/bench/fixtures/compile_argument_count_refused.iyi" --prelude
clean_must_pass "a super of an initialize the superclass's module writes refusal" check_refusal "$REPO/bench/fixtures/compile_super_initialize_refused.iyi" --prelude
clean_must_pass "a name only a file a module requires imported refusal" check_refusal "$REPO/bench/fixtures/compile_required_import_refused.iyi" --prelude
clean_must_pass "a module's class object refusal" check_refusal "$REPO/bench/fixtures/compile_module_object_refused.iyi" --prelude
clean_must_pass "overloads that compare a G(M) with no size refusal" check_refusal "$REPO/bench/fixtures/compile_unsized_overload_refused.iyi" --prelude
clean_must_pass "a generic's proc pointer with parameter types refusal" check_refusal "$REPO/bench/fixtures/compile_typed_generic_pointer_refused.iyi" --prelude
clean_must_pass "a new on a class value whose subclass a module gives its initialize refusal" check_refusal "$REPO/bench/fixtures/compile_module_initialize_refused.iyi" --prelude
clean_must_pass "a variable of a root type refusal" check_refusal "$REPO/bench/fixtures/compile_root_variable_refused.iyi" --prelude
clean_must_pass "a splat's member of another number type refusal" check_refusal "$REPO/bench/fixtures/compile_splat_literal_refused.iyi" --prelude
clean_must_pass "another class for a generic module's self refusal" check_refusal "$REPO/bench/fixtures/compile_module_self_refused.iyi" --prelude
clean_must_pass "a bare trait with an associated type is no instance variable's type" check_refusal "$REPO/bench/fixtures/compile_trait_ivar_refused.iyi"
clean_must_pass "a bare trait with an associated type is no union member of an instance variable's type" check_refusal "$REPO/bench/fixtures/compile_trait_nilable_ivar_refused.iyi"
clean_must_pass "a bare trait with an associated type is no union member of a variable's type" check_refusal "$REPO/bench/fixtures/compile_trait_union_refused.iyi"
clean_must_pass "a bare trait with an associated type is no element type of an array literal" check_refusal "$REPO/bench/fixtures/compile_trait_array_refused.iyi"
clean_must_pass "a trait with associated types written with its arguments types a parameter" check_trait_generic_ok "$REPO/bench/fixtures/compile_trait_generic_ok.iyi"
clean_must_pass "a require in a macro branch that also holds code runs where hosted runs it" check_compiler_stdout "$REPO/bench/fixtures/compile_require_macro_mixed.iyi" "$WORK/out_cr_compile_require_macro_mixed.txt"
clean_must_pass "declarations in a block are refused, those a body or an expansion holds are built" check_dynamic_declarations
clean_must_pass "initialisers are ranked as hosted ranks them" check_init_rank_run
clean_must_pass "instance variables no guess reads are refused, the guessed ones are built" check_ivar_guesses
clean_must_pass "a class variable a top-level def assigns is refused" check_refusal "$REPO/bench/fixtures/compile_toplevel_def_cvar_refused.iyi"
clean_must_pass "an instance variable a class method assigns is refused" check_refusal "$REPO/bench/fixtures/compile_class_method_ivar_refused.iyi"
clean_must_pass "an instance variable a top-level class method assigns is refused" check_refusal "$REPO/bench/fixtures/compile_toplevel_receiver_def_ivar_refused.iyi"
clean_must_pass "a class variable assigned in another's value has no initializer" check_refusal "$REPO/bench/fixtures/compile_cvar_nested_value_refused.iyi"
clean_must_pass "a cast to Object gives no type to an instance variable" check_refusal "$REPO/bench/fixtures/compile_ivar_cast_object_refused.iyi"
clean_must_pass "a cast to a union with Object is refused" check_refusal "$REPO/bench/fixtures/compile_ivar_cast_union_refused.iyi"
clean_must_pass "an array of Object gives no type to an instance variable" check_refusal "$REPO/bench/fixtures/compile_ivar_array_of_object_refused.iyi"
clean_must_pass "an element of a typed tuple gives no guess" check_refusal "$REPO/bench/fixtures/compile_ivar_tuple_index_refused.iyi"
clean_must_pass "a constant whose value never comes is refused" check_refusal "$REPO/bench/fixtures/compile_const_noreturn_refused.iyi" --prelude
clean_must_pass "a call on a constant gives no guess" check_refusal "$REPO/bench/fixtures/compile_ivar_constant_call_refused.iyi"
clean_must_pass "an assignment's value is its target's guess" check_refusal "$REPO/bench/fixtures/compile_cvar_opassign_refused.iyi"
clean_must_pass "a typed class variable's value is read for nothing" check_refusal "$REPO/bench/fixtures/compile_cvar_typed_value_refused.iyi"
clean_must_pass "an instance variable read in a class method is refused" check_refusal "$REPO/bench/fixtures/compile_class_method_ivar_read_refused.iyi"

if [ "$baseline_ok" -eq 1 ]; then

prove_mutation "corrupt arithmetic operation in test fixture" \
  "$REPO/bench/fixtures/compile_arith.iyi" \
  'v1 &- v2' \
  'v1 &+ v2' \
  -- check_fixture_rc "$REPO/bench/fixtures/compile_arith.iyi" 26 || status=1

mutate_compiler_source "a parameter's default value gives no guess" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  $'      if default = @arg_defaults[name]?\n        return guess_type(default)\n      end' \
  $'      nil' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_ivar_nil_default_refused.iyi"
mutate_compiler_source "a parameter assigned conditionally takes the restriction" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '    return false unless @conditional_nest == 0' \
  '    nil' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_restriction_conditional_refused.iyi"

mutate_compiler_source "an alias of a StaticArray sized past an Int32 is built" \
  "$REPO/src/compiler/types/lookup.iyi" \
  "    return size_not_integer(number) unless number.value.to_i?" \
  "    nil" \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_static_array_alias_big_refused.iyi"
mutate_compiler_source "an alias of a StaticArray sized by a constant past an Int32 is built" \
  "$REPO/src/compiler/types/lookup.iyi" \
  "    return size_not_integer(number) unless number.value.to_i?" \
  "    nil" \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_static_array_alias_big_const_refused.iyi"

mutate_compiler_source "an undefined constant in a restriction is the def's own failure" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '    if missing || CallMatch.private_path_message?(message)' \
  '    if CallMatch.private_path_message?(message)' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_restriction_undefined_refused.iyi"
mutate_compiler_source "typeof in a restriction is the def's own failure" \
  "$REPO/src/compiler/semantic/match.iyi" \
  ' || message == "can'"'"'t use typeof in type restrictions"' \
  '' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_restriction_typeof_refused.iyi"
mutate_compiler_source "every restriction that does not resolve is hosted's error for the call" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '      return MatchAttempt.hard(message) if CallMatch.evaluates_restriction?(ts, defining, owner, written, arg_type)' \
  '      return MatchAttempt.hard(message)' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_restriction_undefined_soft.iyi" "$WORK/out_cr_compile_restriction_undefined_soft.txt"

# A written union is resolved with its members checked: a member that cannot be stored refuses it (hosted lookup(Union)
# raises whether or not the lookup is the raising one), through every written type the program has.
mutate_compiler_source "a written union takes a member that cannot be stored" \
  "$REPO/src/compiler/types/type_system.iyi" \
  '    return nil if lookup.can_be_stored?(type)' \
  '    return nil' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_union_object_alias_refused.iyi"
mutate_compiler_source "a declared type's union is resolved without its members checked" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        if (refusing = @merge_hook) && (message = refusing.unstored_refusal(t.as(Type), "in unions"))' \
  '        if false && (refusing = @merge_hook) && (message = refusing.unstored_refusal(t.as(Type), "in unions"))' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_union_object_return_refused.iyi"
mutate_compiler_source "a generic with no arguments in a union is named without its type variables" \
  "$REPO/src/compiler/types/type_system.iyi" \
  '    "can'"'"'t use #{lookup.shown(type)} #{where} yet, use a more specific type"' \
  '    "can'"'"'t use #{type.full_name} #{where} yet, use a more specific type"' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_union_generic_alias_refused.iyi"

# What a macro writes into a def is no declaration: an instance variable only it assigns is refused, whether the macro
# is a call or an inline site, and one anything else declares is not.
mutate_compiler_source "a macro call's assignments in a def are noted as hidden" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    InlineMacroLedger.note_def_expansion(expanded_ast) unless @current_def.nil?' \
  '    nil' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_macro_ivar_call_refused.iyi"
mutate_compiler_source "an inline macro site's assignments in a def are noted as hidden" \
  "$REPO/src/compiler/semantic/inline_macros.iyi" \
  '  InlineMacroLedger.note_def_expansion(expanded) unless in_def.nil?' \
  '  nil' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_macro_ivar_site_refused.iyi"
mutate_compiler_source "the defs of a generic's instance find the generic's macros" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      elsif lookup_type.is_a?(GenericInstanceType) && lookup_type.as(GenericInstanceType).generic_type.is_a?(ModuleType)' \
  '      elsif false && lookup_type.is_a?(GenericInstanceType) && lookup_type.as(GenericInstanceType).generic_type.is_a?(ModuleType)' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_macro_ivar_generic_refused.iyi"
# A macro of a generic module is found from its includer, extender or inheritor: the walk of the ancestors takes an instance
# of a generic for the generic's own macros, from a call, from a type's path, and when it asks who wrote the macro.
mutate_compiler_source "an instance of a generic among the ancestors holds no macros" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return generic.as(ModuleType) if generic.is_a?(ModuleType)' \
  '    return nil if generic.is_a?(ModuleType)' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_generic_module_macro.iyi" "$WORK/out_cr_compile_generic_module_macro.txt"
mutate_compiler_source "a call's macro lookup does not walk the ancestors" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        found = walked.lookup_call_macro_in_scope?(call, seen)' \
  '        found = nil' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_generic_module_macro.iyi" "$WORK/out_cr_compile_generic_module_macro.txt"
mutate_compiler_source "a type's path macro lookup does not walk the ancestors" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        found = walked.lookup_path_macro_in_scope?(call, seen)' \
  '        found = nil' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_generic_module_macro.iyi" "$WORK/out_cr_compile_generic_module_macro.txt"
# An alias named by an include, an extend or a superclass is the type it stands for.
mutate_compiler_source "an include of an alias is the alias" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    type = @program.ancestor_of_alias(@program.lookup_type_node(node.name, @current_type), "an include")' \
  '    type = @program.lookup_type_node(node.name, @current_type)' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_alias_ancestor.iyi" "$WORK/out_cr_compile_alias_ancestor.txt"
mutate_compiler_source "an extend of an alias is the alias" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    type = @program.ancestor_of_alias(@program.lookup_type_node(node.name, @current_type), "an extend")' \
  '    type = @program.lookup_type_node(node.name, @current_type)' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_alias_ancestor.iyi" "$WORK/out_cr_compile_alias_ancestor.txt"
mutate_compiler_source "a superclass that is an alias is the alias" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        superclass = @program.ancestor_of_alias(@program.lookup_superclass_node(sc_node, @current_type), "a superclass")' \
  '        superclass = @program.lookup_superclass_node(sc_node, @current_type)' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_alias_ancestor.iyi" "$WORK/out_cr_compile_alias_ancestor.txt"
# A class variable only a macro writes into a def is refused as an instance variable is: hosted's guess reads the def as
# written. The assignment is noted when the macro is expanded (call or site), and refused where it declares nothing.
mutate_compiler_source "an assignment of a class variable in a macro's expansion is not noted as hidden" \
  "$REPO/src/compiler/semantic/inline_macros.iyi" \
  '    @found[node] = true if node.target.is_a?(InstanceVar) || node.target.is_a?(ClassVar)' \
  '    @found[node] = true if node.target.is_a?(InstanceVar)' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_macro_cvar_call_refused.iyi"
mutate_compiler_source "a class variable no declaration holds is declared by a hidden assignment" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          if @program.uninferable_class_vars.includes?("#{mod_type.full_name} #{cvar_node.name}") || InlineMacroLedger.def_hidden_assign?(node)' \
  '          if @program.uninferable_class_vars.includes?("#{mod_type.full_name} #{cvar_node.name}")' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_macro_cvar_site_refused.iyi"
mutate_compiler_source "the generic's class variable is named without its type variables" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '|| InlineMacroLedger.def_hidden_assign?(node)
            return refuse(node, untyped_variable(cvar_node, "class variable", cvar_node.name, mod_type))' \
  '|| InlineMacroLedger.def_hidden_assign?(node)
            return refuse(node, "can'"'"'t infer the type of class variable '"'"'#{cvar_node.name}'"'"' of #{mod_type.full_name}")' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_macro_cvar_generic_refused.iyi"
# Every module's guessed variable is declared before a body is typed (declare_module_copies, declare_guessed), so the check
# below sees a variable a guess typed as declared. Refusing a hidden assignment whatever the declarations hold would refuse
# compile_macro_ivar_declared's module and generic class, which hosted builds.
mutate_compiler_source "a hidden assignment refuses a variable a module declares" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'if mod_type.lookup_instance_var?(ivar_node.name).nil? && (uninferable_ivar?(mod_type, ivar_node.name) || InlineMacroLedger.def_hidden_assign?(node))' \
  'if InlineMacroLedger.def_hidden_assign?(node)' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_macro_ivar_declared.iyi" "$WORK/out_cr_compile_macro_ivar_declared.txt"
mutate_compiler_source "a hidden assignment refuses a variable a generic instance declares" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'if gen_type.lookup_instance_var?(ivar_node.name).nil? && (uninferable_ivar?(gen_type, ivar_node.name) || InlineMacroLedger.def_hidden_assign?(node))' \
  'if InlineMacroLedger.def_hidden_assign?(node)' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_macro_ivar_declared.iyi" "$WORK/out_cr_compile_macro_ivar_declared.txt"

# The search roots are read in order by IyiPath#find. Reading them backwards makes
# the second root's module win, which compile_search's exit code shows.
mutate_compiler_source "search roots read in reverse order" \
  "$LOADER_SRC" \
  '@entries.each do |entry|' \
  '@entries.reversed.each do |entry|' \
  -- check_search_rc "$REPO/bench/fixtures/compile_search.iyi" 11

# The initialiser order is a hash of the module path. Replacing the hash with a
# constant leaves the tie-break by path, which runs compile_order's modules the
# other way round from the shipped compiler.
mutate_compiler_source "initialiser order ignores the path hash" \
  "$LOADER_SRC" \
  '    hash ^ (hash >> 31)' \
  '    0_u64' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_order.iyi" "$WORK/out_cr_compile_order.txt"

# Only an imported module's initialiser is reordered: a required file runs where its require is written. Ranking
# every loaded file by the hash (each file a require or an import reaches, a require's first load not left out) runs
# compile_require_order's five required files out of their written order.
mutate_compiler_source "required files are reordered by the hash" \
  "$LOADER_SRC" \
  $'      info.user_imports.each { |fn| imported[fn] = true }\n    end\n    modules.each do |info|\n      info.loads.each_value { |list| list.each { |fn| imported.delete(fn) } }\n    end' \
  $'      info.imports.each { |fn| imported[fn] = true }\n    end' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_require_order.iyi" "$WORK/out_cr_compile_require_order.txt"

# Hosted splices the imported modules' initialisers at the entry's first node that is not a require, module, import
# or using line. compile_require_order_mark starts with an annotation, so its imported module runs before its five
# required files; counting every require as the entry's header runs them first.
mutate_compiler_source "an entry's require below its first other node runs before the imported modules" \
  "$LOADER_SRC" \
  '      elsif !(node.is_a?(ModuleHeader) || node.is_a?(UsingDecl) || node.is_a?(Nop))' \
  '      elsif false' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_require_order_mark.iyi" "$WORK/out_cr_compile_require_order_mark.txt"

# A require written below code runs where it is written (Loader.run_order): compile_require_late prints aMdm1bcBZ.
# Putting each require's place before the code of its file runs b's c before b, and the entry's b before its 1.
mutate_compiler_source "a required file's code runs before the code written above its require" \
  "$COMPILER_SRC" \
  '      top_level << node if marks' \
  '      top_level.unshift(node) if marks' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_require_late.iyi" "$WORK/out_cr_compile_require_late.txt"

# The imported modules' code goes after the entry's header block, and the rest of the entry's code after it: running
# them after the whole entry puts M, d and m after Z.
mutate_compiler_source "the imported modules run after the entry's code" \
  "$LOADER_SRC" \
  '    while header > 0 && cut < nodes.size' \
  '    while cut < nodes.size' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_require_late.iyi" "$WORK/out_cr_compile_require_late.txt"

# A require inside a top-level `{% if %}` or `{% else %}` runs where it is written (compile_require_macro_if prints
# arbsZ, as hosted). The typed pipeline's declarations pass splices the branch in place before the units are sorted, so
# the branch's requires are placed as written ones are (the codegen-era placement of a branch's requires in
# Compiler.extract_declarations was dead under the typed pipeline and went with it). Putting them first runs s and r
# before a.
mutate_compiler_source "a require in a top-level {% if %} runs before the code written above it" \
  "$COMPILER_SRC" \
  '      top_level << node if marks' \
  '      top_level.unshift(node) if marks' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_require_macro_if.iyi" "$WORK/out_cr_compile_require_macro_if.txt"

# The `new` an `initialize` makes is written where the `def initialize` is, end line included (hosted
# `new_def.at(initialize)`): an omitted `__END_LINE__` is that def's last line, `__LINE__` its first. compile_new_magic
# writes the lines of a class, an inherited initialize, a generic class and a struct, and a double splat.
mutate_compiler_source "the new an initialize makes keeps only its start location" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  'new_def = Def.new("new", node.args.map { |a| a.clone.as(Arg) }, Nop.new).at(node)' \
  'new_def = Def.new("new", node.args.map { |a| a.clone.as(Arg) }, Nop.new).at(node.location)' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_new_magic.iyi" "$WORK/out_cr_compile_new_magic.txt"

# The `new` an inherited initialize makes for a subclass of a generic instance is made again from the initialize.
mutate_compiler_source "the new made again from an inherited initialize keeps only its start location" \
  "$REPO/src/compiler/semantic/new.iyi" \
  '    made = Def.new("new", init.args.map { |arg| arg.clone.as(Arg) }, Nop.new).at(init)' \
  '    made = Def.new("new", init.args.map { |arg| arg.clone.as(Arg) }, Nop.new).at(init.location)' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_new_magic.iyi" "$WORK/out_cr_compile_new_magic.txt"

# The forwarded initialize call is written where the def is, so the omitted defaults it takes are the def's.
mutate_compiler_source "the initialize call a new forwards is written at the def's start only" \
  "$REPO/src/compiler/semantic/new.iyi" \
  '    init.at(anchor)' \
  '    init.at(anchor.location)' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_new_magic.iyi" "$WORK/out_cr_compile_new_magic.txt"

# A class that includes a generic module instance finds the `new` the module's initialize made on the instance's
# metaclass, where hosted looks a `new` up through the metaclasses of the parents (compile_generic_include).
mutate_compiler_source "a generic module instance is skipped by the walk of the metaclasses a new is looked up in" \
  "$REPO/src/compiler/semantic/method_lookup.iyi" \
  '      elsif parent.is_a?(GenericModuleInstanceType)
        metas << parent.as(GenericModuleInstanceType).metaclass' \
  '      elsif false
        metas << parent.as(GenericModuleInstanceType).metaclass' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_generic_include.iyi" "$WORK/out_cr_compile_generic_include.txt"

# A module's metaclass never searches above itself for a `new`, so a module reached through another module is not
# searched (hosted lookup_new_in_ancestors? is false off a class): the last cases of compile_generic_include.
mutate_compiler_source "a module's metaclass looks a new up in its own parents" \
  "$REPO/src/compiler/semantic/method_lookup.iyi" \
  '    return false if module_metaclass?(type)' \
  '    return false if module_metaclass?(type) && type.object_id == 0' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_generic_include.iyi" "$WORK/out_cr_compile_generic_include.txt"

# `T` of a module's initialize is the module instance's argument for the including class, as for a generic class.
mutate_compiler_source "the parameter of a generic module's def is not read in the instance the includer holds" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    return nil unless declared.is_a?(GenericClassType) || declared.is_a?(GenericModuleType)' \
  '    return nil unless declared.is_a?(GenericClassType)' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_generic_include.iyi" "$WORK/out_cr_compile_generic_include.txt"

# A variable a generic module only assigns (`@b = 7`) is declared by its guess, as a generic class's is.
mutate_compiler_source "a generic module's guessed variable is never declared" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '      if og.owner.is_a?(NonGenericClassType) || og.owner.is_a?(GenericClassType) || og.owner.is_a?(GenericModuleType)
        declare_guessed(program, owners, og)' \
  '      if og.owner.is_a?(NonGenericClassType) || og.owner.is_a?(GenericClassType)
        declare_guessed(program, owners, og)' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_generic_include.iyi" "$WORK/out_cr_compile_generic_include.txt"

# A generic class does not look its `new` up in its ancestors (hosted new.cr sets lookup_new_in_ancestors? on a class that is
# not generic only): a `new` of another arity finds the argument-less one of Reference above it and builds.
mutate_compiler_source "a generic class looks its new up in its ancestors" \
  "$REPO/src/compiler/semantic/method_lookup.iyi" \
  '    return false if instance.is_a?(GenericClassType) || generic_class_instance_ancestor?(instance.as(ModuleType).parents)' \
  '    return false if false' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_generic_nested_new_refused.iyi"

# A string literal names a parameter from outside (compile_param_string_name): read as a name only when it is an
# identifier, the fixture does not parse.
mutate_compiler_source "a string literal is no external parameter name" \
  "$REPO/src/compiler/syntax/parser.iyi" \
  '    if allow_external_name && (@token.type == TokenKind::IDENT || string_literal_start?)' \
  '    if allow_external_name && (@token.type == TokenKind::IDENT)' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_param_string_name.iyi" "$WORK/out_cr_compile_param_string_name.txt"

# `responds_to?` with no receiver is a test on self (compile_self_responds_to): a call of a method nobody defines.
mutate_compiler_source "responds_to? with no receiver is an ordinary call" \
  "$REPO/src/compiler/syntax/parser.iyi" \
  '    when Keyword::RESPONDS_TO_QUESTION
      return parse_responds_to(Var.new("self").at(location)).at(location)' \
  '    when Keyword::RESPONDS_TO_QUESTION
      nil' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_self_responds_to.iyi" "$WORK/out_cr_compile_self_responds_to.txt"

# The program is no self (compile_toplevel_self_refused): typed, `responds_to?` in a top-level def builds.
mutate_compiler_source "self in a top-level def is the program" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  ' if sc.is_a?(SemanticProgram)' \
  ' if false' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_toplevel_self_refused.iyi"

# A free variable nothing in the def names is not unbound (compile_forall_unused): the match refused every call of the def.
mutate_compiler_source "a free variable no text of the def names is unbound" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '          deferred = true unless FreeNameFinder.mentioned_in?(definition, free_names[j])' \
  '          nil' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_forall_unused.iyi" "$WORK/out_cr_compile_forall_unused.txt"

# A class takes the `initialize` of the first ancestor that has one, so a variable only another included module's
# initialize assigns (or a method of it) is nil in the class: the class holds its own nilable copy of the module's
# declaration (hosted process_owner_guessed_instance_var_declaration), where the port read the module's Int32 and
# printed its zero. compile_include_nilable writes N for the nil ones.
mutate_compiler_source "a class reads the module's non-nilable variable where its own initializers leave it unassigned" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '    klass.instance_vars[name] = copy' \
  '    klass.lookup_instance_var?(name)' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_include_nilable.iyi" "$WORK/out_cr_compile_include_nilable.txt"

mutate_compiler_source "a non-generic module's guessed variable is not handed to the class that includes it" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '        candidates[name] = generic_module ? nil : guess.type unless candidates.has_key?(name)' \
  '        generic_module' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_include_nilable.iyi" "$WORK/out_cr_compile_include_nilable.txt"

# A macro parameter's `__LINE__` and `__END_LINE__` default are the lines of the macro call (hosted interpreter.cr
# `default_value.expand_node(call.location, call.end_location)`), where the port read the macro's own.
mutate_compiler_source "a macro parameter's magic default is the line of the macro definition" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      return default.as(MagicConstant).expand_node(call.location, call.end_location)' \
  '      return default.as(MagicConstant).expand_node(default.location, default.end_location)' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_macro_magic_default.iyi" "$WORK/out_cr_compile_macro_magic_default.txt"

mutate_compiler_source "a macro parameter's __END_LINE__ default is the first line of the macro call" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      return default.as(MagicConstant).expand_node(call.location, call.end_location)' \
  '      return default.as(MagicConstant).expand_node(call.location, call.location)' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_macro_magic_default.iyi" "$WORK/out_cr_compile_macro_magic_default.txt"

# Hosted types a module's default in the including class and reads its parameter's name there (the last included
# module's `T` wins): SizeA and SizeB both read the size of the one `T`.
mutate_compiler_source "a module's default reads its own include's argument, not the name the including class finds first" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '            inner.initializer_type_vars = names' \
  '            inner.initializer_type_vars = binding.type_vars' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_generic_include.iyi" "$WORK/out_cr_compile_generic_include.txt"

# A bare parameter of an argument list is solved in the level below it, however deep the chain (DeepK: the parameters
# are X, V, U, T), and a concrete argument is kept (DeepConstant).
mutate_compiler_source "a bare parameter of an ancestor's argument is not solved in the level below" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          solved = env[bound.as(TypeParameterType).name]?' \
  '          solved = nil' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_generic_include.iyi" "$WORK/out_cr_compile_generic_include.txt"

mutate_compiler_source "a concrete argument of an ancestor is read raw" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        elsif !TypeQueries.unbound?(bound)
          solved = bound' \
  '        elsif false
          solved = bound' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_generic_include.iyi" "$WORK/out_cr_compile_generic_include.txt"

# A module whose guess is none leaves the including class without the variable.
# The includer asks the module it includes (uninferable_ivar? reads the parents of a type, and the ancestors whose body the
# guess pass read): the two reads overlap for a module, so the proof takes both away.
mutate_compiler_source "a module's unguessable variable is not looked for when the includer reads it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return true if uninferable_ivar?(type, name, Set(UInt64).new)
    own = type.is_a?(GenericInstanceType) ? type.as(GenericInstanceType).generic_type : type
    return false unless own.is_a?(ModuleType)
    ancestor_holders(own.as(ModuleType), [] of ModuleType).each do |ancestor|
      return true if @program.uninferable_ivars.includes?("#{ancestor.full_name} #{name}")
    end' \
  '    return false if type.nil_type?' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_generic_guess_refused.iyi"

# An alias written as a generic argument (`include Typed(Count)`, `< AliasBase(Count)`) is the type it names.
mutate_compiler_source "an alias is kept as the argument of a generic parent" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        args = node.type_vars.map { |arg| remove_alias_if_simple(parent_argument_type?(arg, owner, node, entry) || lookup_type_node(arg, parent_argument_scope(arg, owner, node))) }' \
  '        args = node.type_vars.map { |arg| parent_argument_type?(arg, owner, node, entry) || lookup_type_node(arg, parent_argument_scope(arg, owner, node)) }' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_generic_include.iyi" "$WORK/out_cr_compile_generic_include.txt"

# A require of a file being loaded loads nothing (hosted marks a file required before it parses it), so a require cycle, a
# file requiring itself and a file requiring the entry are no-ops: compile_require_cycle prints mabcCBAZ. Exiting on
# a file being loaded, as the loader did for every one of them, refuses the fixture.
mutate_compiler_source "a require of a file being loaded is an import cycle" \
  "$LOADER_SRC" \
  '      return unless by_import && @import_chain.includes?(clean_fn)' \
  '      return if false' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_require_cycle.iyi" "$WORK/out_cr_compile_require_cycle.txt"

# A require of a file being loaded loads nothing: counting it as the require that loads the entry runs the entry's code
# again at c's require of it (m, then a's require, then Z, after mabc).
mutate_compiler_source "a require of a file being loaded is the require that loads it" \
  "$LOADER_SRC" \
  '        unless entry.is_import || @modules.has_key?(clean_res) || @import_stack.includes?(clean_res)' \
  '        unless entry.is_import || @modules.has_key?(clean_res)' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_require_cycle.iyi" "$WORK/out_cr_compile_require_cycle.txt"

# A glob loads the `.cr` files of the directory sorted by name, and with `**` those of each subdirectory after them,
# the subdirectories sorted too (compile_require_glob prints madbnqrzkZ).
mutate_compiler_source "a glob loads a directory's files in reverse order" \
  "$LOADER_SRC" \
  '    files.sorted.each { |name| into << Loader.collapse(Loader.clean_path(Loader.join(dir, name))) }' \
  '    files.sorted.reversed.each { |name| into << Loader.collapse(Loader.clean_path(Loader.join(dir, name))) }' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_require_glob.iyi" "$WORK/out_cr_compile_require_glob.txt"
mutate_compiler_source "a recursive glob walks the subdirectories in reverse order" \
  "$LOADER_SRC" \
  '    dirs.sorted.each { |name| gather_dir_files(' \
  '    dirs.sorted.reversed.each { |name| gather_dir_files(' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_require_glob.iyi" "$WORK/out_cr_compile_require_glob.txt"
mutate_compiler_source "a recursive glob loads a directory's subdirectories before its files" \
  "$LOADER_SRC" \
  $'    files.sorted.each { |name| into << Loader.collapse(Loader.clean_path(Loader.join(dir, name))) }\n    dirs.sorted.each { |name| gather_dir_files(Loader.clean_path(Loader.join(dir, name)), recursive, into) }' \
  $'    dirs.sorted.each { |name| gather_dir_files(Loader.clean_path(Loader.join(dir, name)), recursive, into) }\n    files.sorted.each { |name| into << Loader.collapse(Loader.clean_path(Loader.join(dir, name))) }' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_require_glob.iyi" "$WORK/out_cr_compile_require_glob.txt"
mutate_compiler_source "a glob without ** walks the subdirectories" \
  "$LOADER_SRC" \
  '        dirs << name if recursive' \
  '        dirs << name' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_require_glob.iyi" "$WORK/out_cr_compile_require_glob.txt"
mutate_compiler_source "a glob loads the .iyi files of a directory" \
  "$LOADER_SRC" \
  '      elsif name.ends_with?(".cr")' \
  '      elsif name.ends_with?(".cr") || name.ends_with?(".iyi")' \
  -- check_compiler_stdout "$REPO/bench/fixtures/compile_require_glob.iyi" "$WORK/out_cr_compile_require_glob.txt"

# A name with an extension is that file, and a directory's `name/name.cr` is a name's last candidate (compile_require_name
# prints xywzZ): without them the loader looks for `y.cr.iyi` and refuses the fixture.
mutate_compiler_source "a require of a name with an extension adds another extension" \
  "$LOADER_SRC" \
  '        candidates << (written.ends_with?(".iyi") ? written : "#{written}.iyi") unless written.ends_with?(".cr")' \
  '        candidates << "#{written}.iyi"' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_require_name.iyi" "$WORK/out_cr_compile_require_name.txt"
mutate_compiler_source "a require does not look for name/name.cr" \
  "$LOADER_SRC" \
  '        candidates << "#{written}/#{Loader.basename(stem)}.cr"' \
  '        candidates << "#{written}/#{Loader.basename(stem)}.crx"' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_require_name.iyi" "$WORK/out_cr_compile_require_name.txt"

# A trailing separator is no name (compile_require_name: `./s/` is s/s.cr, File.basename reads `s/` as `s`): without that the
# loader looks for `s//.cr`.
mutate_compiler_source "a require of a name with a trailing separator keeps its .cr" \
  "$LOADER_SRC" \
  '        stem = last_name.ends_with?(".cr") ? last_name[0, last_name.bytesize - 3] : last_name' \
  '        stem = last_name' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_require_name.iyi" "$WORK/out_cr_compile_require_name.txt"
mutate_compiler_source "a require of a name with a trailing separator ends in an empty name" \
  "$LOADER_SRC" \
  '    while stop > 1 && path.byte_at(stop - 1) == 47_u8' \
  '    while false' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_require_name.iyi" "$WORK/out_cr_compile_require_name.txt"

# A non-ASCII name (section 2g): cutting a path by its character count instead of its bytes drops the end of a name that
# holds one.
check_utf8_name() {
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  check_utf8_name_run
}
if [ "$HOST_OS" = windows ]; then
  echo "    host-limited: the non-ASCII name proof is not run on $HOST_ID"
else
  mutate_compiler_source "a path is cut by its character count" \
    "$LOADER_SRC" \
    '      s = s[2, s.bytesize - 2]' \
    '      s = s[2, s.size - 2]' \
    -- check_utf8_name
  mutate_compiler_source "a leading ./ keeps the separators after it" \
    "$LOADER_SRC" \
    "      while s.starts_with?('/')" \
    '      while false' \
    -- check_utf8_name
fi

# Hosted keys a loaded file by its expanded path: keying it by its collapsed spelling alone loads compile_cwd_spelling's
# module twice, once by its absolute and once by its relative name, and runs its code twice.
check_cwd_spelling() {
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  check_cwd_spelling_run
}
mutate_compiler_source "a loaded file is keyed by its spelling, not joined to the working directory" \
  "$LOADER_SRC" \
  '    key = Loader.collapse(Loader.absolute(fn, @working_dir))' \
  '    key = Loader.collapse(fn)' \
  -- check_cwd_spelling

# A require is read where the loader found it, under the name it found it by: looking for the written name with `.iyi` added,
# as the declarations pass did when it looked for the files itself, refuses compile_require_name (`x.cr`, `z/z.cr`).
mutate_compiler_source "a require is looked for from the unit's normalised path" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    files = record.as(Hash(String, Array(String)))[name]?' \
  $'    probe = normalize_path("#{dir_of(here.as(String))}/#{name}.iyi")\n    files = File.exists?(probe) ? [probe] : nil' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_require_name.iyi" "$WORK/out_cr_compile_require_name.txt"

# An initialiser is ranked by the module path its first import wrote (compile_init_rank, compile_init_rank_root): ranking
# it by its file's name relative to the entry's directory orders them as `ie` and `ic` hash instead of `mods/ie` and
# `fxord/ic`.
check_init_rank() {
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  rm -f "$WORK/why"
  check_init_rank_run && return 0
  return 1
}
mutate_compiler_source "an initialiser is ranked by its file's name, not the module path its import wrote" \
  "$LOADER_SRC" \
  '      rank[info.filename] = Loader.init_rank(seed, info.rank_path)' \
  '      rank[info.filename] = Loader.init_rank(seed, info.name)' \
  -- check_init_rank
mutate_compiler_source "a release build orders independent modules by their hash" \
  "$REPO/src/compiler/loader.iyi" \
  '          if chosen < 0 || !release && Loader.rank_before?' \
  '          if chosen < 0 || Loader.rank_before?' \
  -- check_init_rank

# A require is no ordering edge between initialisers (compile_init_require): counting a module's requires among its
# imports runs mods/ia before mods/ie, which requires it.
mutate_compiler_source "a module's ordering edges include the files it requires" \
  "$LOADER_SRC" \
  '      deps = info.edge_imports.dup' \
  '      deps = info.imports.dup' \
  -- check_init_rank

# One file imported under two spellings orders nothing for the second (compile_init_spelling): keeping its edge runs
# lib/pkg/z before mods/u.
mutate_compiler_source "an import of a file already loaded under another spelling is an ordering edge" \
  "$LOADER_SRC" \
  '          edge_filenames << clean_res if first == raw' \
  '          edge_filenames << clean_res' \
  -- check_init_rank
# IYI_INIT_SEED is read as hosted's String#to_u64? reads it: a sign and surrounding whitespace are accepted, a value that is
# no UInt64 is 0.
mutate_compiler_source "a seed with a sign or whitespace is 0" \
  "$LOADER_SRC" \
  '    first = first + 1 if first < last && bytes[first] == 43_u8' \
  '    return 0_u64 if bytes[first] == 43_u8' \
  -- check_init_rank
mutate_compiler_source "a seed above the UInt64 range wraps" \
  "$LOADER_SRC" \
  '      return 0_u64 if seed > (0xffffffffffffffff_u64 - digit) // 10_u64' \
  '      return 0_u64 if false' \
  -- check_init_rank

# One file reached through roots that spell it differently is one file (compile_path_abs): the declarations pass reads the
# file each import named from the loader, and looking again finds it by the root's own spelling, a second file, whose
# constant CZ is then declared twice.
mutate_compiler_source "the declarations pass looks an import up again" \
  "$LOADER_SRC" \
  '          @resolutions[key] = ImportResolution.new(clean_res, chosen.canonical, chosen.expanded, using_segments(chosen.expanded, context)) unless @resolutions.has_key?(key)' \
  '          nil' \
  -- check_init_rank
# A search root written `./lib` names its files as written (compile_init_dot_root): cleaned to `lib`, the file lib/pkg/z that
# lib/w imports as `pkg/z` and lib/pkg/y as `z` has one name, y's edge to it orders z before y, and z runs first.
# Windows writes the root on a line of its own, with its separators turned, so the mutant changes both.
mutate_compiler_source "a search root is named as cleaned, not as written" \
  "$LOADER_SRC" \
  $'          written << Loader.windows_separators(part)\n        {% else %}\n          written << part' \
  $'          written << path\n        {% else %}\n          written << path' \
  -- check_init_rank
# An entry's header names its root from the entry's path made absolute too (compile_header_cwd): `app/main.iyi` run from
# `src` ends with no `/app/main.iyi` as written.
mutate_compiler_source "an entry's header root is asked of the path as written only" \
  "$LOADER_SRC" \
  '      expanded = Loader.collapse(Loader.absolute(written, working_dir))' \
  '      expanded = written' \
  -- check_init_rank

# An entry's header is read past a byte order mark, past a module's @[Unsafe] mark and past blank lines with CRLF line ends
# (compile_header_forms): each reading dropped finds no header, so no root, and the entry's import is not found.
mutate_compiler_source "an entry's header is not read past a byte order mark" \
  "$LOADER_SRC" \
  '    body = text.starts_with?("\u{FEFF}") ? text[3, text.bytesize - 3] : text' \
  '    body = text' \
  -- check_init_rank
mutate_compiler_source "an entry's header is not read past an @[Unsafe] mark" \
  "$LOADER_SRC" \
  '    (line == "@[Unsafe]" || line.starts_with?("@[Unsafe(")) && !line.includes?("call:")' \
  '    false' \
  -- check_init_rank
mutate_compiler_source "an entry's header lines are not stripped of their line ends" \
  "$LOADER_SRC" \
  $'      trimmed = line.strip\n      next if trimmed.empty?' \
  $'      trimmed = line\n      next if trimmed.empty?' \
  -- check_init_rank

# A StaticArray size written with a suffix or a sign names a type of its own, as hosted names it: `2`, `2_u8` and `+2` are
# three types (compile_static_array_spelled), each overload and each union member apart.
mutate_compiler_source "a StaticArray's cache key forgets how its size was written" \
  "$REPO/src/compiler/types/types.iyi" \
  ' : "#{cache_name(element_type)}, #{written.value_key}:#{written.kind}"' \
  ' : "#{cache_name(element_type)}, #{written.value_key}"' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_static_array_spelled.iyi" "$WORK/out_cr_compile_static_array_spelled.txt"

mutate_compiler_source "a StaticArray size written as a literal is kept by its number" \
  "$REPO/src/compiler/types/lookup.iyi" \
  '    StaticSize.new(number.value.to_i64, number)' \
  '    StaticSize.new(number.value.to_i64, NumberLiteral.new(number.value.to_i64.to_s))' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_static_array_spelled.iyi" "$WORK/out_cr_compile_static_array_spelled.txt"

# A checked Float64 to Float32 conversion raises past Float32's range and not at an infinity (empty_prelude_float_narrow,
# empty_prelude_float_narrow_low): each part of hosted's `(arg < -MAX || arg > MAX) && arg != 2 * arg` is a proof of its own.
NARROW_CHECK='        raise_overflow_cond(low, low.builder.build_and(low.builder.build_or(below, above), finite))'
mutate_compiler_source "a checked float narrowing never raises" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  "$NARROW_CHECK" \
  '        nil' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/empty_prelude_float_narrow.iyi" "$WORK/out_cr_empty_prelude_float_narrow.txt"
mutate_compiler_source "a checked float narrowing raises at an infinity" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  "$NARROW_CHECK" \
  '        raise_overflow_cond(low, low.builder.build_or(below, above))' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/empty_prelude_float_narrow.iyi" "$WORK/out_cr_empty_prelude_float_narrow.txt"
mutate_compiler_source "a checked float narrowing does not raise above Float32's maximum" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  "$NARROW_CHECK" \
  '        raise_overflow_cond(low, low.builder.build_and(below, finite))' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/empty_prelude_float_narrow.iyi" "$WORK/out_cr_empty_prelude_float_narrow.txt"
mutate_compiler_source "a checked float narrowing does not raise below Float32's minimum" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  "$NARROW_CHECK" \
  '        raise_overflow_cond(low, low.builder.build_and(above, finite))' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/empty_prelude_float_narrow_low.iyi" "$WORK/out_cr_empty_prelude_float_narrow_low.txt"

# Sentences that name the cause as hosted does (compile_next_proc_refused, compile_ivar_union_refused,
# compile_require_missing_refused, compile_ambiguous_value_refused).
mutate_compiler_source "next in a proc literal is told as no target" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return refuse(node, "invalid next")' \
  '      return refuse(node, "next has no target here")' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_next_proc_refused.iyi"
mutate_compiler_source "an initializer's refusal names the declared type joined to the value's without merging them" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          seen = target_type.is_a?(GenericClassInstanceType) ? val_type.full_name : @program.type_merge(decl_type, val_type).full_name' \
  '          seen = "(#{decl_type.full_name} | #{val_type.full_name})"' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_ivar_union_refused.iyi"
mutate_compiler_source "a block ending with a call that has an argument that never returns binds its free output" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if block_type.is_a?(NoReturnType) && untyped_in_hosted?(blk.body)' \
  '    if false && block_type.is_a?(NoReturnType) && untyped_in_hosted?(blk.body)' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_noreturn_block_refused.iyi" --prelude
mutate_compiler_source "an interpolation with a part that never returns is NoReturn, and so is the call that holds it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    elsif type_of?(node).is_a?(NoReturnType)
      set_type(node, @program.string_type)' \
  '    elsif false
      set_type(node, @program.string_type)' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_noreturn_interp_refused.iyi" --prelude
mutate_compiler_source "a require that finds no file says module" \
  "$LOADER_SRC" \
  '        shown = target ? target.expanded : mod_path
        if entry.is_import' \
  '        shown = target ? target.expanded : mod_path
        if true' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_require_missing_refused.iyi"
mutate_compiler_source "an ambiguous implicit cast of a value that is no literal names 0" \
  "$REPO/src/compiler/semantic/match.iyi" \
  'node.is_a?(SymbolLiteral) ? node.to_s : type.to_s' \
  'node.is_a?(SymbolLiteral) ? node.to_s : "0"' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_ambiguous_value_refused.iyi"

mutate_compiler_source "a class is a module for include" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '  # names all ask it ("Service is not a module, it'"'"'s a class").
  def module? : Bool
    false' \
  '  # names all ask it ("Service is not a module, it'"'"'s a class").
  def module? : Bool
    true' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_include_class_refused.iyi"
mutate_compiler_source "an enum is a module for include" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '  # An enum is no module: `include` and `extend` refuse it and a `module` of its name is refused (hosted EnumType#module?).
  def module? : Bool
    false
  end' \
  '  def module? : Bool
    true
  end' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_include_enum_refused.iyi"
mutate_compiler_source "a module may include itself" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    raise("cyclic include detected") if include_cycle?(mod)' \
  '    nil' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_include_self_refused.iyi"
mutate_compiler_source "a C struct field assigned another type is told what the field has and what it was given" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'        return refuse(node, ErrorSites.at_place ivar.as(MetaTypeVar).location, "field \'#{field_name}\' of #{scope.as(NonGenericClassType).type_desc}' \
  $'        return refuse(node, ErrorSites.at_place ivar.as(MetaTypeVar).location, "field is not ported: \'#{field_name}\' of #{scope.as(NonGenericClassType).type_desc}' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_cfield_unsafe_refused.iyi"
mutate_compiler_source "a named argument is named by its position" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'        keys << "\'#{entry.name}\'"' \
  $'        keys << "#1"' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_named_free_refused.iyi"
mutate_compiler_source "a def the call's names do not fit is compared with its arguments" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      next if named_types && CallError.named_reason(d, args.size, named_types, written, objects)[0] >= 0' \
  $'      next if false' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_named_overload_refused.iyi"
mutate_compiler_source "a call on a virtual type is named by the virtual type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return type.as(VirtualType).base_type if type.is_a?(VirtualType)' \
  '    nil' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_virtual_concrete_refused.iyi"
mutate_compiler_source "a call on the virtual type of an abstract class is named by the base" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          refuse_uncovered(node, lookup_subtype, node.name, node.args, found.matches) unless first_pass' \
  '          refuse_uncovered(node, receiver, node.name, node.args, found.matches) unless first_pass' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_virtual_abstract_refused.iyi"
mutate_compiler_source "a class method on a virtual type is named by the class, not its metaclass" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        lookup_subtype = type_node_metaclass(subtype) || subtype' \
  '        lookup_subtype = subtype' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_virtual_meta_refused.iyi"
mutate_compiler_source "a method called on a value of a typedef is told about the type it names" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'owner = obj_t.is_a?(TypeDefType) ? obj_t.as(Type) : virtual_report_type(rec_type)' \
  $'owner = virtual_report_type(rec_type)' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_typedef_value_refused.iyi"
mutate_compiler_source "new on a typedef's name is told about the typedef, not its metaclass" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    elsif @in_type_args == 0 && t.is_a?(TypeDefType)\n' \
  $'    elsif @in_type_args == 0 && t.is_a?(TypeDefType) && false\n' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_typedef_new_refused.iyi"
mutate_compiler_source "a proc literal in a constant is the def previous_def asks about" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      if @literal_enclosing.nil? && @reach_owner != 0_u64' \
  $'      if false' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_previous_def_const_refused.iyi"
mutate_compiler_source "new of a generic class by its bare name is told about allocate" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'            if made = @new_generic\n              vars = made.type_vars' \
  $'            if made = nil.as(GenericClassType?)\n              vars = made.type_vars' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_generic_new_refused.iyi"
mutate_compiler_source "an instance variable read is told as undefined" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'        # Hosted undefined_instance_variable (exception.cr 398-413), the same sentence an instance variable read in a def gets.\n        return refuse(node, untyped_variable(node, "instance variable", node.name, owner))' \
  $'        return refuse(node, "undefined instance variable \'#{node.name}\' for #{owner.full_name}")' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_ivar_read_refused.iyi"
mutate_compiler_source "a name the module does not declare is told it is not exported" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'    if absent.empty?\n      raise("#{unit.to_s} does not export' \
  $'    if true\n      raise("#{unit.to_s} does not export' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_import_absent_refused.iyi"
# The errors a mutated compiler's refusal carries, against hosted's (probe_errors_lines).
check_probe_errors_rebuilt() {
  local fixture="$1" rc=0
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  rm -f "$WORK/mut_refusal$EXE"
  "$IYI" build --prelude=empty -o "$WORK_NATIVE/mut_shipped$EXE" "$(native_path "$fixture")" > "$WORK/mut_shipped.log" 2>&1 || true
  port_compile "$WORK_NATIVE/mut_refusal$EXE" "$(native_path "$fixture")" > "$WORK/mut_refusal.log" 2>&1 || rc=$?
  if [ "$rc" -ne 1 ] || [ -e "$WORK/mut_refusal$EXE" ]; then
    echo "INVALID MUTANT: unexpected acceptance or crash" >&2
    cat "$WORK/mut_refusal.log" >&2
    return 2
  fi
  probe_errors_lines hosted "$WORK/mut_shipped.log" > "$WORK/mut_probe_hosted.txt"
  probe_errors_lines port "$WORK/mut_refusal.log" > "$WORK/mut_probe_port.txt"
  cmp -s "$WORK/mut_probe_hosted.txt" "$WORK/mut_probe_port.txt" && return 0
  set_why "the refusal carries other errors than hosted's: $(tr '\n' '|' < "$WORK/mut_probe_port.txt")"
  return 1
}
mutate_compiler_source "only the first def that does not type is told" \
  "$REPO/src/compiler/compiler.iyi" \
  '    return errors[0] if errors.size == 1' \
  '    return errors[0] if true' \
  -- check_probe_errors_rebuilt "$REPO/bench/fixtures/compile_probe_errors_refused.iyi"
mutate_compiler_source "the errors of several defs are not set after the first as Error lines" \
  "$REPO/src/compiler/compiler.iyi" \
  $'    rest = errors[1, errors.size - 1].map { |message| "\\nError: #{message}" }.join' \
  $'    rest = errors[1, errors.size - 1].map { |message| "\\n#{message}" }.join' \
  -- check_probe_errors_rebuilt "$REPO/bench/fixtures/compile_probe_errors_refused.iyi"
mutate_compiler_source "the probes are not collected" \
  "$REPO/src/compiler/compiler.iyi" \
  '    typed.visitor.probe_collect = collect unless @config.keep_going || LateInstances.discovering?' \
  '    typed.visitor.probe_collect = nil' \
  -- check_probe_errors_rebuilt "$REPO/bench/fixtures/compile_probe_errors_refused.iyi"
CALLED_REFUSED="$REPO/bench/fixtures/compile_probe_errors_called_refused.iyi"
mutate_compiler_source "a call of a def that did not type and declares no return type is typed again" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return false if key.nil? || !definition.return_type.nil? || @dead_depth > 0' \
  '    return false if true || key.nil? || !definition.return_type.nil? || @dead_depth > 0' \
  -- check_probe_errors_rebuilt "$CALLED_REFUSED"
mutate_compiler_source "a call of a def that did not type says again what the def said" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return @told.includes?(refusal.origin.object_id)' \
  '      return false' \
  -- check_probe_errors_rebuilt "$CALLED_REFUSED"
mutate_compiler_source "a def met after the first error of its probe is taken for one that was told" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return @told.includes?(refusal.origin.object_id)' \
  '      return true' \
  -- check_probe_errors_rebuilt "$CALLED_REFUSED"
mutate_compiler_source "a name that does not resolve in a def ends the compile" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      refuse_port(message) unless @probing' \
  '      refuse_port(message)' \
  -- check_probe_errors_rebuilt "$CALLED_REFUSED"
check_def_parens() {
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  def_parens_refused && { set_why "a def's parameters without parentheses are still refused"; return 0; }
  return 1
}
mutate_compiler_source "a def takes its parameters without parentheses" \
  "$REPO/src/compiler/syntax/parser.iyi" \
  $'          unexpected_token("parentheses are mandatory for def parameters")\n        end\n      when TokenKind::OP_AMP' \
  $'          unexpected_token("def parameters need parentheses")\n        end\n      when TokenKind::OP_AMP' \
  -- check_def_parens
# A glob asks the file system for its directory as written (compile_require_glob_dotdot): collapsing it first builds the
# program.
check_glob_dotdot() {
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  glob_dotdot_refused && return 0
  set_why "compile_require_glob_dotdot is not refused"
  return 1
}
if [ "$HOST_ID" = windows-x86_64 ]; then
  echo "    host-limited: a glob's directory is collapsed before the file system is asked (Win32 collapses it either way; nothing tells the two apart on $HOST_ID)"
else
  mutate_compiler_source "a glob's directory is collapsed before the file system is asked" \
    "$LOADER_SRC" \
    '    dir = Loader.clean_path(Loader.join(rel.as(String), mod_path[0, slash + 1]))' \
    '    dir = Loader.collapse(Loader.clean_path(Loader.join(rel.as(String), mod_path[0, slash + 1])))' \
    -- check_glob_dotdot
fi

# A top-level macro call that expands to a `require` is read where it is written (compile_require_macro_call prints
# a1p2q12fdeZ). Without the expansion the declarations pass reads a require the loader never saw and refuses the fixture.
mutate_compiler_source "a macro call's expansion is not read by the loader" \
  "$LOADER_SRC" \
  '          if expansions < 1000' \
  '          if false' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_require_macro_call.iyi" "$WORK/out_cr_compile_require_macro_call.txt"
# A top-level call or macro loads no file, so it is not a file read past a `skip_file` site the loader could not expand
# (compile_require_skip_site prints a, compile_require_skip_site_file prints rZ): counting it refuses both fixtures.
mutate_compiler_source "a call or macro after an unreadable skip_file site counts as a file loaded past it" \
  "$LOADER_SRC" \
  '        if into[loaded, into.size - loaded].any? { |entry| entry.macro_def.nil? && entry.macro_call.nil? }' \
  '        if into.size > loaded' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_require_skip_site.iyi" "$WORK/out_cr_compile_require_skip_site.txt"
# A macro written in a module is called as `Mod.name`: the loader keys it by its owner.
mutate_compiler_source "a macro call on a type is looked up by its bare name" \
  "$LOADER_SRC" \
  '    owner.is_a?(Path) ? "#{owner.as(Path).names.join("::")}.#{call.name}" : call.name' \
  '    call.name' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_require_macro_call.iyi" "$WORK/out_cr_compile_require_macro_call.txt"
# A macro of a required file is known to the calls below that require.
mutate_compiler_source "a macro defined in a loaded file is unknown to later calls" \
  "$LOADER_SRC" \
  '    list << a_macro' \
  '    list << a_macro if false' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_require_macro_call.iyi" "$WORK/out_cr_compile_require_macro_call.txt"
# The file a macro call requires runs at the require inside the expansion, between what the expansion writes before and
# after it (1 p 2), not before the call or after the file.
mutate_compiler_source "a macro call's expansion is not placed where its require is" \
  "$REPO/src/compiler/compiler.iyi" \
  '    elsif node.is_a?(Call) && marks && Compiler.expansion_requires?(node)' \
  '    elsif node.is_a?(Call) && marks && false' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_require_macro_call.iyi" "$WORK/out_cr_compile_require_macro_call.txt"
# A `..` with nothing before it is kept, so `../main` is not the entry (compile_require_main_up prints ABM).
check_main_up_mutant() {
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  rm -f "$WORK/why"
  check_main_up_run && return 0
  return 1
}
mutate_compiler_source "a leading .. is dropped from a normalised path" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        parts << seg unless absolute' \
  '        parts << seg if false' \
  -- check_main_up_mutant

# A directory named like a candidate is no file (compile_require_dirname prints xZ).
mutate_compiler_source "a directory named like a candidate is a file" \
  "$LOADER_SRC" \
  '      return cleaned if EntrySource.file?(cleaned)' \
  '      return cleaned if EntrySource.exists?(cleaned)' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_require_dirname.iyi" "$WORK/out_cr_compile_require_dirname.txt"

# A macro's expansion in a type is read with type_nest set, as hosted reads it (inline_macros.iyi expand_inline_macro), so a
# require it writes is refused with hosted's sentence. Without it the expansion's require is read and the port refuses r by
# another sentence (the loader's, for a file with no place), which the check does not take for the same refusal.
check_require_again_refused() {
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  require_again_refused class && { set_why "compile_require_again_class_refused is still refused with hosted's sentence"; return 0; }
  require_again_refused module && { set_why "compile_require_again_module_refused is still refused with hosted's sentence"; return 0; }
  set_why "compile_require_again_class_refused and compile_require_again_module_refused are not refused with hosted's sentence"
  return 1
}
mutate_compiler_source "a require a macro writes in a type is read as one at the top level" \
  "$REPO/src/compiler/semantic/inline_macros.iyi" \
  '  parser.type_nest = 1 if in_type' \
  '  nil' \
  -- check_require_again_refused

# The loader reads the same text without type_nest, so the declarations do not take the tree it kept (SiteTrees).
mutate_compiler_source "the loader's tree of a text with a require is taken for a type's body" \
  "$REPO/src/compiler/semantic/inline_macros.iyi" \
  '    return nil if in_type && TextScan.includes?(text, "require", 2)' \
  '    nil' \
  -- check_require_again_refused

# A macro call written in a class body, whose macro writes a require, is refused with hosted's sentence
# (require_macro_call_type_refused): without type_nest on the call's expansion the port reads the require, finds r no place
# and refuses it by another sentence.
check_require_macro_call_refused() {
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  require_macro_call_refused && { set_why "require_macro_call_type_refused is still refused with hosted's sentence"; return 0; }
  set_why "require_macro_call_type_refused is not refused with hosted's sentence"
  return 1
}
mutate_compiler_source "a require a macro call writes in a type is read as one at the top level" \
  "$REPO/src/compiler/macros/engine.iyi" \
  '    parser.type_nest = 1 if inside_type' \
  '    nil' \
  -- check_require_macro_call_refused

# A macro call is read inside a type by where the call is written, not by the type its macro is written in
# (compile_require_macro_scope prints arZ): keyed on the macro's own type, `Mo.rq` at the top level is refused as a require
# written in a type.
mutate_compiler_source "a macro call is read inside the type its macro is written in" \
  "$REPO/src/compiler/macros/engine.iyi" \
  '    parser.type_nest = 1 if inside_type' \
  '    parser.type_nest = 1 unless scope_name == "<Program>"' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_require_macro_scope.iyi" "$WORK/out_cr_compile_require_macro_scope.txt"

# A require of a file already loaded, written below a module header's first code, loads nothing: the module's lowering
# leaves it out (compile_require_header prints ceaMZ). Left in, it stops the lowering at the Require.
mutate_compiler_source "a require left in a module's body reaches the lowering" \
  "$REPO/src/compiler/compiler.iyi" \
  '      next if child.is_a?(Require)' \
  '      next if false' \
  -- check_compiler_stdout_or_refusal "$REPO/bench/fixtures/compile_require_header.iyi" "$WORK/out_cr_compile_require_header.txt"

# A file first required below a module header's first code is read inside the module (require_header_first_refused): without
# the splice the port declares the file's types at the top level, and a file a hook is the first to load runs nowhere.
check_header_body_first() {
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  header_body_first && { set_why "the file first required in the module header's body is still declared in the module"; return 0; }
  return 1
}
mutate_compiler_source "a file first required in a module header's body is declared at the top level" \
  "$REPO/src/compiler/compiler.iyi" \
  '    Compiler.splice_header_requires(resolved)' \
  '    nil' \
  -- check_header_body_first
check_finished_first() {
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  init_rank_port finished_first "$FR_DIR" first_refused.iyi && { set_why "the file a hook loads first still runs after the program"; return 0; }
  return 1
}
mutate_compiler_source "a file a macro finished hook loads first runs nowhere" \
  "$REPO/src/compiler/compiler.iyi" \
  '              Loader.splice_hooked(fn, resolved, runtime_by_unit, placed, runtime)' \
  '              nil' \
  -- check_finished_first
mutate_compiler_source "a file a macro finished hook loads first is declared with the program's own" \
  "$REPO/src/compiler/loader.iyi" \
  '    return if placed.has_key?(fn)
    all = {} of String => ModuleInfo' \
  '    return if true
    all = {} of String => ModuleInfo' \
  -- check_finished_first

# Section 2h: each check rebuilds the mutated compiler and runs the section's own comparison with the shipped compiler's
# results; a divergence is what the mutation makes (the reason is the check's own).
check_port_fn() {
  if ! rebuild_mutated_compile; then
    set_why "the mutated compiler did not build"
    return 2
  fi
  rm -f "$WORK/why"
  "$@" && return 0
  [ -s "$WORK/why" ] || set_why "the section's comparison fails"
  return 1
}
# A require of a name that does not start with a dot is read on IYI_PATH alone: its file is not the one beside the requiring
# file (q9.iyi, which prints N), the first root answers, a shard's name/src/ form and a glob are found.
mutate_compiler_source "a require of a plain name reads the requiring file's directory first" \
  "$LOADER_SRC" \
  '      return find_on_path(mod_path) unless relative' \
  '      return find_on_path(mod_path) if false' \
  -- check_port_fn req_path_port
mutate_compiler_source "the last search root answers a require" \
  "$LOADER_SRC" \
  '    roots = @written_entries' \
  '    roots = @written_entries.reversed' \
  -- check_port_fn req_path_port
mutate_compiler_source "a require of a plain name ending in /* is no glob" \
  "$LOADER_SRC" \
  '    glob = mod_path.ends_with?("/*") || mod_path.ends_with?("/**")' \
  '    glob = mod_path.starts_with?(".") && (mod_path.ends_with?("/*") || mod_path.ends_with?("/**"))' \
  -- check_port_fn req_path_port
mutate_compiler_source "a require does not look for a shard's name/src form" \
  "$LOADER_SRC" \
  '      candidates << "#{src}/#{path_stem}.cr"' \
  '      candidates << "#{src}/#{path_stem}.crx"' \
  -- check_port_fn req_path_port
# The names half of an import (`import a/b::{x}`, `::*`) reads the module `A::B` its path spells, and a file that does not
# declare it is refused with the sentence for what it has: another header, or none.
mutate_compiler_source "an import's names are read from the module of the file, not the type its path spells" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    found = @program.lookup_type_path?(Path.new(segments, true), @current_type)' \
  '    found = @program.loaded_units[normalize_path(file)]? || @program.lookup_type_path?(Path.new(segments, true), @current_type)' \
  -- check_port_fn header_names_port
mutate_compiler_source "a file with another header is told it has none" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    if header && header != written' \
  '    if false' \
  -- check_port_fn header_names_port
mutate_compiler_source "the module an import spells is looked up without camelcase" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    segments = (namespace || written.split("/")).map { |segment| MacroStrings.camelcase(segment) }' \
  '    segments = (namespace || written.split("/"))' \
  -- check_port_fn header_names_port
# A name stays exported though the declaration that stands is unmarked (compile_export_redef).
mutate_compiler_source "a whole import leaves out the def that replaced a pub one" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        add_imported_defs(name, defs) if exported_name?(unit.as(ModuleType), name) && !defs.empty?' \
  '        add_imported_defs(name, defs) if defs.any? { |d| d.visibility != Visibility::Private }' \
  -- check_port_fn export_redef_port
mutate_compiler_source "a selective import asks the standing def's visibility" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      next if exported_name?(unit, name)' \
  '      next if exported_name?(unit, name) && unit.types.has_key?(name)' \
  -- check_port_fn export_redef_port
mutate_compiler_source "a macro that replaced a pub one is not imported" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return false unless unit.macros.has_key?(name) && exported_name?(unit, name)' \
  '    return false unless unit.macros.has_key?(name) && unit.macros[name].any? { |item| !iyi_unexported?(unit, item.visibility) }' \
  -- check_port_fn export_redef_port
mutate_compiler_source "a selective import of a def's name leaves the macro of it" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'          end\n          import_macro(unit.as(ModuleType), name)' \
  $'          end\n          import_macro(unit.as(ModuleType), name) unless unit.as(ModuleType).defs.has_key?(name)' \
  -- check_port_fn export_redef_port
mutate_compiler_source "a reopened annotation records no export" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'    record_export(scope, name, node.visibility)\n    if found = existing' \
  $'    record_export(scope, name, node.visibility) unless existing\n    if found = existing' \
  -- check_port_fn export_redef_port
mutate_compiler_source "a reopened annotation stays public" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      found.visibility = Visibility::Private if iyi_unexported?(scope, node.visibility)' \
  '      found.visibility = Visibility::Private if false' \
  -- check_port_fn export_redef_port
# A private top-level name is its file's own: another file's is no name, and the file's own is found.
mutate_compiler_source "a private top-level name of another file is found" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return false unless candidate.private? && candidate.namespace.is_a?(SemanticProgram)' \
  '    return false' \
  -- check_port_fn private_file_port
mutate_compiler_source "a private top-level name is hidden from its own file" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return false if places.any? { |place| place.macro_expansion || TopLevelVisitor.expanded_source(place.filename) == written_in }' \
  '    return false if false' \
  -- check_port_fn private_file_port
mutate_compiler_source "a file that declares inside a private type of another file gets no name for it" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    !declares_inside?(candidate, written_in, 0)' \
  '    true' \
  -- check_port_fn private_file_port
# Two files' private types of one name are two types, and so are one file's and the program's.
mutate_compiler_source "two files' private types of one name are one type" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    kept = @program.declared_name(name, node.visibility == Visibility::Private, path.location || node.location)' \
  '    kept = name' \
  -- check_port_fn private_file_port
mutate_compiler_source "a file reads the program's type before its own private one" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    lookup_type(own || public_twin(name) || name)' \
  '    lookup_type(public_twin(name) || own || name)' \
  -- check_port_fn private_file_port
mutate_compiler_source "a file with no private type of a name reads another file's before the program's" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    lookup_type(own || public_twin(name) || name)' \
  '    lookup_type(own || name)' \
  -- check_port_fn private_file_port
mutate_compiler_source "a type of a name two files have prints the name it is kept under" \
  "$REPO/src/compiler/lower/helpers.iyi" \
  '  str = low.analysed.program.twin_names.empty? ? text : KeptNames.shown(text)' \
  '  str = text' \
  -- check_port_fn private_file_port
mutate_compiler_source "an error names a type of a name two files have as it is kept" \
  "$REPO/src/compiler/compiler.iyi" \
  '    (message = @refusal) ? KeptNames.shown(message) : nil' \
  '    @refusal' \
  -- check_port_fn private_file_port
# A global path reads the names the files without a header import: the program's types come first, a file with a header needs
# the import of its own, and a macro's path needs none; a type's alias is read as the type.
# A block's output binds the free variable beside a nil, through the type system (a union's rest is bound as a whole).
mutate_compiler_source "a captured block's output binds without the type system" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                      if FreeBindings.bind(output, bt, free_names, bound, type_node_system(@program), @program.written_owner(target_def), rec_type)' \
  '                      if FreeBindings.bind(output, bt, free_names, bound)' \
  -- check_port_fn free_block_output_port
# An alias is read with the imports of its own file; a block parameter written with an alias is the type it names.
# An alias is read with the imports of the file that wrote it.
mutate_compiler_source "an alias is read with the imports of the file that asks for it" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      if imports = @program.written_imports(@value)' \
  '      if imports = nil.as(Hash(String, Type)?)' \
  -- check_port_fn typing_port imports_apart
# A receiverless call the receiver's own defs do not take asks the imports next (two lookups: the arms and the pinned one).
mutate_compiler_source "a receiverless call that the receiver's defs do not take is refused" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      return around if around.error || around.cover_all?\n      found = around unless around.empty?' \
  '' \
  -- check_port_fn scope_fallthrough_port
mutate_compiler_source "a call with no receiver on a virtual self asks no imports" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    return nil unless node.obj.nil?\n    name = node.name' \
  $'    return nil if true || !node.obj.nil?\n    name = node.name' \
  -- check_port_fn scope_fallthrough_port
# A tuple that is not a member of a union but implements one is converted to it.
mutate_compiler_source "a tuple assigned into a union is not converted to its compatible member" \
  "$REPO/src/compiler/lower/cast.iyi" \
  '    compatible = target.union_types.find { |ut| value_type.implements?(ut) }' \
  '    compatible = target.union_types.find { |ut| false && value_type.implements?(ut) }' \
  -- check_port_fn tuple_union_cast_port
mutate_compiler_source "a tuple member of a union assigned into a union is not converted" \
  "$REPO/src/compiler/lower/cast.iyi" \
  '  casts = value_type.union_types.select { |vt| needs_value_cast_inside_union?(vt, target) }' \
  '  casts = [] of Type' \
  -- check_port_fn tuple_union_cast_port
# A macro another module exports and the file imported is found by its calls.
mutate_compiler_source "an imported macro is not found by a call" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    imports ? @program.lookup_imported_macro?(call, self) : nil' \
  '    nil' \
  -- check_port_fn import_macro_port
# A struct under a trait member of a union is copied as it is, from a union and as one value.
mutate_compiler_source "a union's struct member under a trait member is not a member" \
  "$REPO/src/compiler/lower/cast.iyi" \
  '      if !(vt.is_a?(TupleInstanceType) || vt.is_a?(NamedTupleInstanceType)) && vt.implements?(ut)' \
  '      if TypeQueries.reference_like?(vt) && vt.implements?(ut)' \
  -- check_port_fn struct_trait_union_port
mutate_compiler_source "a struct value under a trait member is not a member" \
  "$REPO/src/compiler/lower/cast.iyi" \
  '  if !member && !(value_type.is_a?(TupleInstanceType) || value_type.is_a?(NamedTupleInstanceType))' \
  '  if !member && TypeQueries.reference_like?(value_type)' \
  -- check_port_fn struct_trait_union_port
# A lib argument a `to_unsafe` converts is that call's value.
[ "$HOST_OS" = windows ] || mutate_compiler_source "a lib argument keeps the object whose to_unsafe converts it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        target.arg_nodes[position] = converted' \
  '        target.arg_nodes[position] = target.arg_nodes[position]' \
  -- check_port_fn lib_to_unsafe_port
# A branch typed with no concrete receiver for its call, whose receiver has one at the end, is typed again with the generic instances made first.
mutate_compiler_source "a branch typed with no concrete receiver is not typed again when a subclass made after has an instance" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '  def check_leaf_calls : Nil' \
  $'  def check_leaf_calls : Nil\n    return nil' \
  -- check_port_fn late_branch_port
mutate_compiler_source "an instance made late has the whole program typed again" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return false unless LateInstances.local? && ClosuredHints.in_place?' \
  '    return false' \
  -- check_port_fn late_branch_port
mutate_compiler_source "a def typed before a late instance is taken as it was typed" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  ' && !moved.includes?(made.definition.object_id)' \
  '' \
  -- check_port_fn late_branch_port
mutate_compiler_source "what calls a def with a late call in it stands" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      (users[owner]? || next).each { |user| queue << user }' \
  '      next' \
  -- check_port_fn late_ring_port
mutate_compiler_source "an instance is taken whatever block it was typed with" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        if made.alone && made.failed.nil?' \
  '        if made.failed.nil?' \
  -- check_port_fn late_again_port
mutate_compiler_source "what a value typed once was typed with is forgotten" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  ' || instance.once' \
  '' \
  -- check_port_fn late_again_port
mutate_compiler_source "a constant that holds a late call stands" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return nil if @program.reach_consts.any? { |_, consts| consts.any? { |const| moved.includes?(const.object_id) } }' \
  '    nil' \
  -- check_port_fn late_const_port
mutate_compiler_source "a variable's own value that reaches a late call stands" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @speculation.once_calls.each do |call|' \
  '    ([] of Call).each do |call|' \
  -- check_port_fn late_values_port
mutate_compiler_source "narrowings of forgotten defs are asked" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @late_narrowings = @late_narrowings.reject { |site| walk.met?(site.node) }' \
  '    nil' \
  -- check_port_fn late_narrowing_port
mutate_compiler_source "the program's own code keeps what its nodes were typed as" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    root.accept(walk)' \
  '    nil' \
  -- check_port_fn late_again_port
mutate_compiler_source "a macro one file imported is not found by a call written in another file" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    @file_import_macros.each_value do |each_table|' \
  '    Hash(String, Hash(String, Array(ModuleType))).new.each_value do |each_table|' \
  -- check_port_fn macro_program_wide_port
mutate_compiler_source "pointerof is an unsupported path of a Share block" \
  "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    elsif node.is_a?(PointerOf)' \
  '    elsif node.is_a?(PointerOf) && false' \
  -- check_port_fn share_pointerof_port
[ "$HOST_OS" = windows ] || mutate_compiler_source "a proc passed to a C function is the proc, not its function pointer" \
  "$REPO/src/compiler/lower/call.iyi" \
  '            values << c_value(low, v.as(Value), arg_t.is_a?(ProcInstanceType) ? arg_t : pt)' \
  '            values << v.as(Value)' \
  -- check_port_fn proc_to_c_port
mutate_compiler_source "the code of every file is the program's one list" \
  "$REPO/src/compiler/loader.iyi" \
  '    into << Expressions.of_file(nodes, info.filename) unless nodes.empty?' \
  '    nodes.each { |node| into << node }' \
  -- check_port_fn file_variables_port
mutate_compiler_source "a file's code is typed over the variables of the one before it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return visit_file_code(node) if node.code_of && ((own' \
  '    return visit_file_code(node) if node.code_of && false && ((own' \
  -- check_port_fn file_variables_port
mutate_compiler_source "what a file's variables are given is told by their name alone" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '    return "program|#{ClosuredHints.told(binding.variable.name)}" if frame.kind == FrameKind::Program && !(node.is_a?(Expressions) && node.code_of)' \
  '    return "program|#{ClosuredHints.told(binding.variable.name)}" if frame.kind == FrameKind::Program' \
  -- check_port_fn file_variables_port
mutate_compiler_source "a file's code closes over the variables of the whole program" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '    if node.is_a?(Expressions) && node.code_of && node.object_id != @frame.node.object_id' \
  '    if node.is_a?(Expressions) && node.code_of && false' \
  -- check_port_fn file_variables_port
mutate_compiler_source "a proc literal takes a value above 128 bytes by value" \
  "$REPO/src/compiler/lower/proc.iyi" \
  '    params << def_param_type(low, at)' \
  '    params << low.typer.llvm_type(at)' \
  -- check_port_fn proc_indirect_port
mutate_compiler_source "a proc call takes a result above 128 bytes by value" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '  if low.typer.passed_indirectly?(proc_type.return_type)
    codegen_proc_call_indirect_result' \
  '  if false && low.typer.passed_indirectly?(proc_type.return_type)
    codegen_proc_call_indirect_result' \
  -- check_port_fn proc_indirect_port
mutate_compiler_source "a variable an && assigns a leaf call to is not filtered" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        @type_filters = TypeFilters.assign_var(value_type_filters, name) if needs_type_filters?' \
  '        @type_filters = nil' \
  -- check_port_fn leaf_assign_port
mutate_compiler_source "a local declared with a leaf call is not declared" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          leave_untyped_local(v.name, val)' \
  '          nil' \
  -- check_port_fn leaf_assign_port
mutate_compiler_source "a literal that holds a leaf call is an argument refused for its type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    leaf_arg = node.args.any? { |arg| type_of?(arg).nil? && leaf_call_below?(arg) }' \
  '    leaf_arg = node.args.any? { |arg| type_of?(arg).nil? && leaf_call?(arg) }' \
  -- check_port_fn leaf_assign_port
mutate_compiler_source "a declaration stores the value of a call that traps" \
  "$REPO/src/compiler/lower/lower.iyi" \
  '  # As codegen_assign: a value that ends the block (a call with no type, which traps) is stored nowhere.
  return if block_ended?(low)' \
  '  # As codegen_assign: a value that ends the block (a call with no type, which traps) is stored nowhere.' \
  -- check_port_fn leaf_assign_port
mutate_compiler_source "a variable assigned a leaf call before the && ends is not filtered" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          next if cond_vars.has_key?(name) || cond_untyped.has_key?(name)' \
  '          next if true || cond_vars.has_key?(name) || cond_untyped.has_key?(name)' \
  -- check_port_fn leaf_assign_port
# A struct in a tuple that is an instance variable or a getter's answer is changed inside the tuple.
mutate_compiler_source "a tuple's element is read from a loaded copy of the tuple" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '    visit_node_address(low, receiver)' \
  '    visit_node(low, receiver)' \
  -- check_port_fn tuple_element_receiver_port
# A variable narrowed out before a loop is one the loop did not make.
mutate_compiler_source "a variable narrowed out before a loop that assigns it can be nil after it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'          next_vars[name] = end_t\n          changed = true\n' \
  '' \
  -- check_port_fn loop_narrowed_out_port
# The call's end takes the block's writes to a variable that had no type.
mutate_compiler_source "what a block assigns to a variable its branch narrowed out is lost after the call" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'        elsif old_untyped_locals[k]? == narrowed_out_reason(k)\n          old_vars[k] = new_v\n' \
  '' \
  -- check_port_fn block_narrowed_out_port
# `(a = nil) && a` is false for a nil a.
mutate_compiler_source "a condition that reads a narrowed-out variable says nothing about it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  "        # Hosted filters by a variable of no type like any other: \`(a = nil) && a\` is false for a nil *a*.
        if needs_type_filters?" \
  "        if false" \
  -- check_port_fn block_narrowed_out_port
# The type a condition left the read is not how the variable is stored.
mutate_compiler_source "a pointer to a local is typed over the type its read was narrowed to" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    if known = unions[var.name]?\n      held = @program.type_merge(known, held)\n    end\n    if definition' \
  '    if definition' \
  -- check_port_fn pointer_of_union_port
# A write after the pointerof widens it.
mutate_compiler_source "a pointer to a local assigned another type later is not typed again" \
  "$REPO/src/compiler/semantic/closured_hints.iyi" \
  '        @@found.pointers[key] = true unless left == read.type || left.program.type_merge(read.type, left) == read.type' \
  '        @@found.pointers[key] = true if false' \
  -- check_port_fn pointer_of_union_port
# The closure analysis of a body as soon as it is typed finds the reads the union types.
mutate_compiler_source "a body that closes over a variable it assigns again has the whole program typed again" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        if pass.in_place && !widened && !closured_widened && @refusals.size == pass.refusal_mark && closured_in_place?(node)' \
  '        if false && closured_in_place?(node)' \
  -- check_port_fn closed_over_port
mutate_compiler_source "a thrown-away pass leaves the copies it gave the classes" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'take_back_traces(from, pass) if from >= 0 && from < @program.traces.size && (closured_widened || !retyped_in_place?(node))' \
  'from' \
  -- check_port_fn discarded_pass_port
mutate_compiler_source "what a call typed a second time finds is taken back" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'from < @program.traces.size && (closured_widened || !retyped_in_place?(node))' \
  'from < @program.traces.size' \
  -- check_port_fn discarded_pass_port
mutate_compiler_source "a thrown-away pass leaves the instances it made below a class" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'type_node_system(@program).instances.take_back(trace.heir.as(Type).as(GenericClassInstanceType))' \
  'nil' \
  -- check_port_fn discarded_pass_port
mutate_compiler_source "an instance that was typed with what is taken back is kept" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'if entry.traces > from' \
  'if false' \
  -- check_port_fn discarded_pass_port
mutate_compiler_source "what a block inside the list was given is taken back too" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'if trace.nesting > pass.nesting' \
  'if false' \
  -- check_port_fn discarded_pass_port
mutate_compiler_source "the writes the closure analysis found do not say where the strays start" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'from = in_place_found ? in_place_stray_mark(node, pass, settle_from) : stray_mark(pass, !widened.nil?, closured_widened)' \
  'from = stray_mark(pass, !widened.nil?, closured_widened)' \
  -- check_port_fn discarded_pass_port
mutate_compiler_source "a closed-over local that widened again leaves what stands behind it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'behind = ClosuredHints.active.traces_before_widening(pass.closured_mark)' \
  'behind = -1' \
  -- check_port_fn discarded_pass_port
mutate_compiler_source "what a constant or a generic's initializer was typed with is taken back" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'return nil if @program.kept_at > from' \
  'return nil if false' \
  -- check_port_fn discarded_pass_port
mutate_compiler_source "a generic's initializer typed in a pass is not noted" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'note_kept_typing(value, kept_entries)' \
  'nil' \
  -- check_port_fn discarded_pass_port
mutate_compiler_source "the library's values hold what a pass gave the program's classes" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '@program.kept_at = @program.traces.size unless simple_literal?(value) || library_value?(value)' \
  '@program.kept_at = @program.traces.size' \
  -- check_port_fn discarded_pass_port
mutate_compiler_source "defs that widen a local and call the next are typed again without end" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'return nil if @program.stray_instances + stale > STRAY_BUDGET' \
  'return nil if false' \
  -- check_port_fn discarded_chain_port
mutate_compiler_source "a captured block typed before the hints is taken as it was" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return false unless made.epoch == ClosuredHints.active.epoch' \
  '    nil' \
  -- check_port_fn closed_over_port
mutate_compiler_source "a missing library has the whole program typed again" \
  "$REPO/src/compiler/compiler.iyi" \
  '      break if first && first.starts_with?("link: ")' \
  '      nil' \
  -- check_port_fn unlinked_port
mutate_compiler_source "a def typed again calls the copies an earlier call made for a class" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    met = calls_copies?(stays) unless met' \
  '    nil' \
  -- check_port_fn late_copies_port
mutate_compiler_source "a macro in a def typed again lists the copies made since" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    met = @program.copies_listed || @program.inherited_copy_count > @late_copies' \
  '    met = @program.inherited_copy_count > @late_copies' \
  -- check_port_fn late_copies_port
# Another typing from source is asked for only where it can say more.
mutate_compiler_source "every local of a hierarchy whose address is taken has the program typed again" \
  "$REPO/src/compiler/compiler.iyi" \
  '    typed.visitor.settle_addressed' \
  '    nil' \
  -- check_port_fn typed_again_port
mutate_compiler_source "a variable of a closure's own has the body typed in passes" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if @depth > 0
      @captured.add(name)
      @held[name] = @statement unless @held.has_key?(name)
    elsif !@first.has_key?(name)
      @first[name] = @statement
    end' \
  '    @captured.add(name) if @depth > 0
    @held[name] = @statement if @depth > 0 && !@held.has_key?(name)
    if !@first.has_key?(name)
      @first[name] = @statement
    end' \
  -- check_port_fn typed_again_port
mutate_compiler_source "a local whose address is taken is one with those of the other instances" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  "      io << '|' << owner.exact_name if owner && !owner.is_a?(SemanticProgram)" \
  '      return "#{written.location}:#{written.name}"' \
  -- check_port_fn typed_again_port
mutate_compiler_source "a refusal stands though the pointer's local is given another type before it" \
  "$REPO/src/compiler/compiler.iyi" \
  '      ClosuredHints.find_widened_pointers unless first == RETYPED' \
  '      nil' \
  -- check_port_fn typed_again_port
mutate_compiler_source "a local read as its one class before its address is taken stays so" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      @settled = @visitor.of_classes?(type, @classes)' \
  '      @settled = true' \
  -- check_port_fn typed_again_port
# Only a def with no closure in its typed body is lowered without the closure analysis.
mutate_compiler_source "a def that closes over a variable is lowered as one that does not" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '    return add_frame(FrameKind::Def, def_node, nil) if ClosuredHints.closeless?(def_node) # closeless-def' \
  '    return add_frame(FrameKind::Def, def_node, nil)' \
  -- check_port_fn closed_over_port
# A trait is a module: a test for it looks at the subclasses that implement it.
mutate_compiler_source "is_a? of a trait only a subclass implements is false" \
  "$REPO/src/compiler/types/intersect.iyi" \
  '    if module_like?(t2) || t2.is_a?(GenericModuleType) || t2.is_a?(GenericTraitType)' \
  '    if t2.is_a?(NonGenericModuleType) || t2.is_a?(GenericModuleType)' \
  -- check_port_fn trait_below_port
# No value of a trait nothing implements exists: a call on one is a trap.
# No proof that the lowering traps a call on a trait nothing implements (call.iyi): the typer leaves such calls untyped, and
# no fixture brings the lowering a typed one.
mutate_compiler_source "a trait nothing implements lacks the defs every type has" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    TypeQueries.abstract_leaf?(type) || TypeIndirection.nothing_includes?(type)' \
  '    TypeQueries.abstract_leaf?(type)' \
  -- check_port_fn trait_nobody_port
mutate_compiler_source "a cast of what a value nothing implements answers has no operand" \
  "$REPO/src/compiler/lower/helpers.iyi" \
  '  return true if node.is_a?(Var) || low.analysed.leaf_call?(node)' \
  '  return true if node.is_a?(Var)' \
  -- check_port_fn trait_nobody_port
mutate_compiler_source "a proc whose body a value nothing descends from leaves with no type is refused" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'body_type.nil? && (@dead_depth > 0 || inner.leaf_call_below?(body))' \
  'body_type.nil? && @dead_depth > 0' \
  -- check_port_fn trait_nobody_port
mutate_compiler_source "a block that a value nothing descends from leaves with no type is a BUG" \
  "$REPO/src/compiler/lower/block.iyi" \
  'if bt.nil? && reads_untyped_local?(low, block.body)' \
  'if false' \
  -- check_port_fn trait_nobody_port
mutate_compiler_source "a value of a trait nothing implements is stored in a union" \
  "$REPO/src/compiler/lower/cast.iyi" \
  '  return if TypeIndirection.nothing_includes?(value_type)' \
  '  nil' \
  -- check_port_fn trait_nobody_port
# It is the common ancestor of a value of it and one of a class that implements it.
mutate_compiler_source "a trait's value and an implementer's make a union, not the trait" \
  "$REPO/src/compiler/types/merge.iyi" \
  '    TypeQueries.module_like?(t) || t.is_a?(GenericClassType)' \
  '    t.is_a?(NonGenericModuleType) || t.is_a?(GenericClassType)' \
  -- check_port_fn trait_below_port
# A type that implements an instance of a trait implements the trait.
mutate_compiler_source "a class that answers a trait's associated type is not that trait" \
  "$REPO/src/compiler/types/types.iyi" \
  '    @generic_type.as(TraitType).subtype_of?(target)' \
  '    false' \
  -- check_port_fn trait_below_port
# Hosted passed_as_self?: a plain metaclass is no argument.
mutate_compiler_source "a class method a virtual class value's self calls takes a self" \
  "$REPO/src/compiler/lower/call.iyi" \
  '    if !passed_self.nil? && arm.receiver.is_a?(MetaclassType) && !TypeQueries.passed_metaclass?(arm.receiver)' \
  '    if false && arm.receiver.is_a?(MetaclassType) && !TypeQueries.passed_metaclass?(arm.receiver)' \
  -- check_port_fn class_methods_port
# Hosted replaces a parameter in the type a virtual type and a metaclass stand over.
mutate_compiler_source "a variable of type Gen(T) of a generic with subclasses keeps T" \
  "$REPO/src/compiler/types/types.iyi" \
  '      return virtual_type(replaced)
    end
    if type.is_a?(VirtualMetaclassType)' \
  '      return type
    end
    if type.is_a?(VirtualMetaclassType)' \
  -- check_port_fn generic_holds_port
mutate_compiler_source "a variable of type T.class keeps T" \
  "$REPO/src/compiler/types/types.iyi" \
  '      return virtual_type(metaclass_of(replaced))' \
  '      return type' \
  -- check_port_fn generic_holds_port
# Hosted inline_call_return_value.
mutate_compiler_source "a getter wider than its variable answers the variable as it is" \
  "$REPO/src/compiler/lower/call.iyi" \
  '        low.last = ret.is_a?(NilType) ? llvm_nil(low) : upcast(low, low.last.as(Value), node_t.as(Type), ret)' \
  '        low.last = ret.is_a?(NilType) ? llvm_nil(low) : low.last' \
  -- check_port_fn generic_holds_port
mutate_compiler_source "a defer in a spawned block is not walked" \
  "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    elsif node.is_a?(ExceptionHandler)
      # A `defer`' \
  '    elsif false && node.is_a?(ExceptionHandler)
      # A `defer`' \
  -- check_port_fn defer_in_spawn_port
# Hosted binds the call to the types its other arms have.
mutate_compiler_source "a def being typed leaves the call that reaches it untyped" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @speculation.recursive_frames.any? { |frame| frame.cyclic && frame.estimate.nil? && frame.definition.object_id == definition.object_id }' \
  '    false' \
  -- check_port_fn recursive_dispatch_port
mutate_compiler_source "an enum's methods are not normalized" \
  "$REPO/src/compiler/syntax/transformer.iyi" \
  '    transform_many(node.members)
    node
  end

  def transform(node : ExceptionHandler)' \
  '    node
  end

  def transform(node : ExceptionHandler)' \
  -- check_port_fn class_bodies_port
mutate_compiler_source "a trait's variable gives initialize no type" \
  "$REPO/src/compiler/types/to_restriction.iyi" \
  '    if type.is_a?(TraitType) && !bare_generic_trait?(type)' \
  '    if false && type.is_a?(TraitType)' \
  -- check_port_fn class_bodies_port
# Hosted AliasType#restrict.
mutate_compiler_source "an argument of a recursive alias's type keeps the alias" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '    signature = unaliased if unaliased' \
  '    signature = unaliased if unaliased && false' \
  -- check_port_fn recursive_alias_port
mutate_compiler_source "what a splat collects loses its alias" \
  "$REPO/src/compiler/semantic/match.iyi" \
  'splat && splat_restriction.is_a?(Splat) ? splat : nil)' \
  'nil)' \
  -- check_port_fn recursive_alias_port
mutate_compiler_source "an alias met while its value is read is endless" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'      mark_recursive\n      return self' \
  $'      refuse_port("infinite recursive definition of alias #{@name}")' \
  -- check_port_fn recursive_alias_union_port
mutate_compiler_source "a union with an alias in it has no methods" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'(hosted lookup_matches_in(AliasType)).\n        member = @program.remove_alias(member) if member.is_a?(AliasType)' \
  '(hosted lookup_matches_in(AliasType)).' \
  -- check_port_fn recursive_alias_union_port
mutate_compiler_source "an alias that names itself bare is a type" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        refuse_port("infinite recursive definition of alias #{endless.to_s}")' \
  '        endless.mark_recursive' \
  -- check_port_fn recursive_alias_union_port
mutate_compiler_source "a recursive alias is resolved as its value alone" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return false if alias_type.nil? || @total_mode' \
  '    return false if true || alias_type.nil? || @total_mode' \
  -- check_port_fn recursive_alias_union_port
mutate_compiler_source "a recursive alias has no class object" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      set_type(node, t.as(AliasType).alias_metaclass)' \
  '      set_type(node, t)' \
  -- check_port_fn recursive_alias_union_port
mutate_compiler_source "a class object of a recursive alias is no argument for the alias's name" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    if instance.is_a?(AliasType) && node.name.is_a?(Path)' \
  '    if false' \
  -- check_port_fn recursive_alias_union_port
mutate_compiler_source "a method's self is typed as the recursive alias" \
  "$REPO/src/compiler/lower/call.iyi" \
  '  owner = TypeIndirection.remove_indirection(owner) if owner.is_a?(GenericClassType) || owner.is_a?(AliasType)' \
  '  owner = TypeIndirection.remove_indirection(owner) if owner.is_a?(GenericClassType)' \
  -- check_port_fn recursive_alias_value_port
mutate_compiler_source "a tuple of a recursive alias is indexed as the alias" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '  t.is_a?(AliasType) ? TypeIndirection.remove_indirection(t.as(Type)) : t.as(Type)' \
  '  t.as(Type)' \
  -- check_port_fn recursive_alias_value_port
mutate_compiler_source "a recursive alias has no instance layout" \
  "$REPO/src/compiler/lower/lower.iyi" \
  '  type = TypeIndirection.remove_indirection(type) if type.is_a?(AliasType)' \
  '' \
  -- check_port_fn recursive_alias_value_port
mutate_compiler_source "a restriction reads a recursive alias's value again" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      found = TypeLookup.new(ts.instances).alias_target(current.as(AliasType))' \
  '      found = TypeLookup.new(ts.instances).alias_value(current.as(AliasType))' \
  -- check_port_fn recursive_alias_value_port
mutate_compiler_source "a recursive alias answers responds_to? by what it stands for" \
  "$REPO/src/compiler/lower/call.iyi" \
  '  return false if written.is_a?(AliasType)' \
  '' \
  -- check_port_fn recursive_alias_value_port
mutate_compiler_source "a missing method on a recursive alias does not name it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if obj_t.is_a?(UnionType) || (obj_t.is_a?(AliasType) && obj_t.to_s != owner.to_s)' \
  '    if obj_t.is_a?(UnionType)' \
  -- check_port_fn recursive_alias_value_port
mutate_compiler_source "a written type takes what a recursive alias stands for" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    @program.remove_alias(self).object_id != object_id' \
  '    false' \
  -- check_port_fn alias_declared_port
mutate_compiler_source "a return of a recursive alias's value is asked alone after others" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        if !fits || ((returns.nil? || returns.empty?) && return_leaves_alias?(value_t.as(Type), rt, scope_self, cd))' \
  '        if !fits || return_leaves_alias?(value_t.as(Type), rt, scope_self, cd)' \
  -- check_port_fn alias_declared_port
mutate_compiler_source "a def of several returns asks its body's recursive alias alone" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      if !return_fits?(bt, declared_ret) || (!several_returns && return_leaves_alias?(bt, rt, self_type, target_def))' \
  '      if !return_fits?(bt, declared_ret) || return_leaves_alias?(bt, rt, self_type, target_def)' \
  -- check_port_fn alias_declared_port
mutate_compiler_source "a pointer that points at itself is laid out through itself" \
  "$REPO/src/compiler/lower/typer.iyi" \
  '      llvm_embedded_type(pointer.element_type, wants_size) unless points_to_itself?(pointer)' \
  '      llvm_embedded_type(pointer.element_type, wants_size)' \
  -- check_port_fn alias_self_pointer_port
# Hosted recursive_struct_checker.cr walks a module's includers and a virtual type's subtypes.
mutate_compiler_source "a struct that holds itself through a trait has a size" \
  "$REPO/src/compiler/semantic/recursive_struct_checker.iyi" \
  ' || current.is_a?(TraitType) || current.is_a?(GenericTraitInstanceType)' \
  '' \
  -- check_port_fn recursive_struct_port
mutate_compiler_source "a struct that holds its abstract base has a size" \
  "$REPO/src/compiler/semantic/recursive_struct_checker.iyi" \
  '      check_members(target, current, current.as(VirtualType).hosted_subtypes) if current.struct?' \
  '      check_members(target, current, current.as(VirtualType).hosted_subtypes) if false' \
  -- check_port_fn recursive_struct_port
# Hosted abstract_def_checker.cr reads a parameter as the argument the class gave it.
mutate_compiler_source "a class answers a generic's abstract def only with its parameter's plain type" \
  "$REPO/src/compiler/semantic/abstract_def_checker.iyi" \
  '    return type_node(type.as(VirtualType).base_type) if type.is_a?(VirtualType)' \
  '    return nil if type.is_a?(VirtualType)' \
  -- check_port_fn abstract_generic_port
mutate_compiler_source "an argument put in place of a parameter is read where the abstract def is written" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'    if written = @impl_scopes[restriction]?\n      owner = written.owner\n      root = written.root\n    end\n    return self_term if' \
  '    return self_term if' \
  -- check_port_fn abstract_generic_port
# Hosted binds the block to the def's type (bindings.cr).
mutate_compiler_source "a captured block keeps the type of the pass that found its def untyped" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if node.is_a?(Block) && (literal = node.fun_literal) && literal.is_a?(ProcLiteral) && literal.def.captured_block' \
  '    if false && node.is_a?(Block) && (literal = node.fun_literal) && literal.is_a?(ProcLiteral)' \
  -- check_port_fn recursive_block_port
mutate_compiler_source "a captured block's output of a generic with subclasses is the bare generic" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                      resolved_output = TypeQueries.virtual_type(block_output_type(output, self_type, target_def))' \
  '                      resolved_output = block_output_type(output, self_type, target_def)' \
  -- check_port_fn recursive_block_port
# Hosted main_visitor.cr 1307-1312 (handle_unpacked_block_argument): the names are the block's own.
mutate_compiler_source "a name in a block's destructured parameter is the variable around it" \
  "$REPO/src/compiler/syntax/ast.iyi" \
  '    if unpacks = @unpacks
      unpacks.each { |_, targets| collect_unpacked(targets, names) }
    end' \
  '    names' \
  -- check_port_fn unpacked_scope_port
# Hosted call.cr 1758-1768 unpacks a lone tuple input of a captured block.
mutate_compiler_source "a captured block's first parameter takes the whole tuple" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                if input_types.size == 1 && blk.args.size > 1 && blk.splat_index.nil? && (lone = input_types[0]).is_a?(TupleInstanceType)' \
  '                if false && (lone = input_types[0]).is_a?(TupleInstanceType)' \
  -- check_port_fn captured_unpack_port
mutate_compiler_source "a kept block unpacks into the variables around it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'                own_names += blk.unpacked_names\n' \
  '' \
  -- check_port_fn kept_block_parameters_port
mutate_compiler_source "a closure in a kept block reads the variables around it for the block's own" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  $'    frame.unpacked = proc_def.unpacked\n' \
  '' \
  -- check_port_fn kept_block_parameters_port
mutate_compiler_source "a proc keeps no self for a class variable" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '    capture_self if frame && frame.self_type.is_a?(VirtualType)' \
  '    nil' \
  -- check_port_fn kept_block_parameters_port
# Hosted call.cr 1724-1731 packs the inputs a splat parameter takes.
mutate_compiler_source "a captured block's splat parameter takes one input" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    packed = inputs - (blk.args.size - 1)' \
  '    packed = 1' \
  -- check_port_fn kept_block_parameters_port
# Hosted Type#metaclass: every type has one, NoReturn too.
mutate_compiler_source "NoReturn has no metaclass" \
  "$REPO/src/compiler/types/unification.iyi" \
  '    if type.is_a?(NoReturnType)
      return type.as(NoReturnType).metaclass
    end' \
  '    return nil if type.is_a?(NoReturnType)' \
  -- check_port_fn typeof_noreturn_port
# Hosted call.cr 1776-1780 names it with new_temp_var_name.
mutate_compiler_source "a captured block's missing parameter is named as an &. parameter is" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'blk.args[index].name : @program.normalizer.new_temp_var_name)' \
  'blk.args[index].name : "__arg#{index}")' \
  -- check_port_fn block_missing_params_port
# Hosted binds the MetaVar of a parameter to the parameter first.
mutate_compiler_source "a closured block parameter's own type is not in its variable's union" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        hints.param_value(owner, arg.name, type, @program, typing_def)' \
  '        type' \
  -- check_port_fn closured_param_port
# A captured block's parameter is that proc's variable, not the writer's of the same name.
mutate_compiler_source "a captured block's parameter is stored in the writer's variable" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                  literal_args.each { |arg| @var_owners.delete(arg.name) }' \
  '                  literal_args.each { |arg| arg.name }' \
  -- check_port_fn closured_param_port
# The variables of a block typed ahead are given to nobody.
mutate_compiler_source "a next typed ahead of the call leaves the block around it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      @block_next_states = [] of LocalTable
      @var_unions = LocalTable.new' \
  '      @var_unions = LocalTable.new' \
  -- check_port_fn block_next_scope_port
# Hosted's PrimitiveType owns no probe.
mutate_compiler_source "a def added to a primitive type is typed where it stands" \
  "$REPO/src/compiler/semantic/definition_typing.iyi" \
  '          if owner.macro_class?
            collect_owner(owner) unless' \
  '          if true
            collect_owner(owner) unless' \
  -- check_port_fn primitive_def_port
# The block's body calls a copy of the literal: the copy's own captures are the closure's.
mutate_compiler_source "a yielded proc literal captures nothing" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '          node.body.accept(ClosureWalk.new(@facts, @visitor, frame, false, true))
        end' \
  '          node.body
        end' \
  -- check_port_fn yielded_proc_port
# Hosted's cleanup rewrites the call.
mutate_compiler_source "a primitive reads only positional arguments" \
  "$REPO/src/compiler/lower/call.iyi" \
  '    unless splatted || written_in_order?(node, arguments)' \
  '    unless splatted || arguments.empty?' \
  -- check_port_fn named_primitive_port
# The member the arm's instance names is read.
mutate_compiler_source "a dispatched tuple index reads the first member" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '  first = primitive.tuple_index
' \
  '  first = 0
' \
  -- check_port_fn mixed_index_port
# A range names several members, a tuple of its own.
mutate_compiler_source "a tuple indexed by a range has its first member's type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          if node.tuple_range
' \
  '          if false
' \
  -- check_port_fn mixed_index_port
# Hosted call.cr 1308-1326 unpacks a lone tuple input.
mutate_compiler_source "a tuple reaches the first of a block's parameters whole" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if inputs.size == 1 && blk.args.size > 1 && (lone = inputs[0]).is_a?(TupleInstanceType)' \
  '    if false && (lone = inputs[0]).is_a?(TupleInstanceType)' \
  -- check_port_fn block_tuple_port
# Hosted IyiMod.check_types_written is asked of each def a module exports.
mutate_compiler_source "an exported def may leave its result out" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    if @current_type.iyi_unit && node.visibility == Visibility::Public' \
  '    if false && @current_type.iyi_unit' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_export_untyped_refused.iyi"
# Hosted DefInstanceKey holds a captured block's type, not the block.
mutate_compiler_source "a def that calls itself with another block is typed anew each time" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      literal_type = (literal = blk.fun_literal) && target_def.uses_block_arg? ? child_type(literal) : nil' \
  '      literal_type : Type? = nil' \
  -- check_port_fn block_recursion_port
# Hosted method_lookup.cr 455: the argument is compatible with what the parameter took.
mutate_compiler_source "a proc whose result a parameter drops is no whole match" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '    argument.is_a?(ProcInstanceType) && taken.is_a?(ProcInstanceType) && TypeIntersect.compatible_proc?(argument, taken)' \
  '    false' \
  -- check_port_fn proc_result_port
# Hosted ProcInstanceType#restrict(ProcNotation) compares the result too.
mutate_compiler_source "a proc written with an arrow takes a proc of another result" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    unless proc_type.return_type.is_a?(NoReturnType)' \
  '    if proc_type.return_type.is_a?(NoReturnType) && free.size < 0' \
  -- check_port_fn proc_result_port
# Hosted NonGenericModuleType#add_including_type leaves it out.
mutate_compiler_source "an unbound instance is an includer of its module" \
  "$REPO/src/compiler/types/types.iyi" \
  '      elsif !TypeQueries.unbound?(self)' \
  '      else' \
  -- check_port_fn module_generic_port
# The parameter's binding is compared as it is written.
mutate_compiler_source "a class as a type argument is not written for an abstract def's check" \
  "$REPO/src/compiler/semantic/abstract_def_checker.iyi" \
  '    held = type.instance_type if type.is_a?(VirtualMetaclassType) || type.is_a?(MetaclassType)' \
  '    held = nil' \
  -- check_port_fn module_generic_port
# Hosted's `ivar.type` is the TypeNode of the variable's type.
mutate_compiler_source "a field's type is a name alone to a macro" \
  "$REPO/src/compiler/semantic/macro_bindings.iyi" \
  '      fact.type_shape = -> : MacroMemberNode { member_shape(held, true) }' \
  '      fact.type_shape = nil' \
  -- check_port_fn field_unions_port
# Hosted codegen.cr visit(Yield) takes them from the splat's place.
mutate_compiler_source "a block's splat parameter takes the first value" \
  "$REPO/src/compiler/lower/block.iyi" \
  '    assign(low, aggregate_field(low, type, tuple, i), member, types[splat_index + i], values[splat_index + i])' \
  '    assign(low, aggregate_field(low, type, tuple, i), member, types[i], values[i])' \
  -- check_port_fn block_splat_port
# Hosted's lookup raises there, and the definition is left to its calls.
mutate_compiler_source "a def whose parameter holds Number is typed on its own" \
  "$REPO/src/compiler/semantic/definition_typing.iyi" \
  '    return nil if holds_unstorable?(scope, written)' \
  '    nil' \
  -- check_port_fn abstract_arguments_port
# Hosted restricts each member by the written one.
mutate_compiler_source "a tuple that holds Number takes no tuple" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '      by_parts = CallMatch.restrict_by_parts(ts, defining, written, arg_type, owner, match_free, bound, self_type) if restriction.error' \
  '      by_parts = CallMatch.restrict_by_parts(ts, defining, written, arg_type, owner, match_free, bound, self_type) if false' \
  -- check_port_fn abstract_arguments_port
# Hosted lowers the value as a def of its own, with its vars analysed.
mutate_compiler_source "an initializer's proc literals have no closure facts" \
  "$REPO/src/compiler/lower/locals.iyi" \
  '  low.current_context.closure_facts = facts
  captured = frame.closured.map' \
  '  captured = frame.closured.map' \
  -- check_port_fn initializer_blocks_port
# Hosted check_share_reach walks the defs a parallel block calls.
mutate_compiler_source "a parallel unit reaches module state unasked" \
  "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    @share.reach_refusal(step.proc_def.as(Def), boundary, call)' \
  '    proof' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_unit_reach_refused.iyi" --prelude
# Hosted leaves state a claim covers to the claim's own proof.
mutate_compiler_source "a claim on the state a parallel unit reaches is not read" \
  "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  $'      next if named.claim\n      why =' \
  '      why =' \
  -- check_port_fn unit_reach_port
# A guess is the type an alias stands for.
mutate_compiler_source "an instance variable made through an alias has the alias for its type" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '    found = @program.remove_alias_if_simple(found)
' \
  '' \
  -- check_port_fn alias_uses_port
# Hosted looks the method up in the instance's metaclass.
mutate_compiler_source "a class method of a generic instance tells no type" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '    if holder.is_a?(GenericClassInstanceType)' \
  '    if false && holder.is_a?(GenericClassInstanceType)' \
  -- check_port_fn alias_uses_port
# Hosted keeps the alias as the type argument, which equals what it stands for.
mutate_compiler_source "an array of a recursive alias is not the array written" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '        return RestrictResult.no_match unless held.is_a?(Type) && held.flow_name == inner.type.as(Type).flow_name' \
  '        return RestrictResult.no_match' \
  -- check_port_fn alias_uses_port
# Hosted's walk of the calls does not enter an AssignWithRestriction.
mutate_compiler_source "a parameter's default hands self out of an initialize" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    node.value.accept(self) if node.restriction.nil?' \
  '    node.value.accept(self)' \
  -- check_port_fn initialize_default_port
mutate_compiler_source "the zeros below a bit are counted one short" \
  "$REPO/src/compiler/lower/call.iyi" \
  '    bit_count(low, b.binop(Op::And, b.binop(Op::Xor, x, every.call(255_i64)), b.sub(x, count.call(1))), every, count)' \
  '    bit_count(low, b.binop(Op::And, x, b.sub(x, count.call(1))), every, count)' \
  -- check_port_fn bit_intrinsics_port
mutate_compiler_source "a funnel shift to the right is one bit short" \
  "$REPO/src/compiler/lower/call.iyi" \
  'b.shl(b.shl(x, count.call(1)), rest)' \
  'b.shl(x, rest)' \
  -- check_port_fn bit_intrinsics_port
mutate_compiler_source "a block that leaves an object of a subclass is not typed again" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    after == entry || @program.type_merge(entry, after) == entry' \
  '    after.subtype_of?(entry)' \
  -- check_port_fn block_leaves_subclass_port
mutate_compiler_source "a static array of any size is what an alias asks for" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  $'    return nil if mine.is_a?(StaticArrayInstanceType) && other.is_a?(StaticArrayInstanceType) && mine.size_literal != other.size_literal\n' \
  '' \
  -- check_port_fn alias_array_size_port
mutate_compiler_source "a union's class object is met by the classes of its members" \
  "$REPO/src/compiler/types/intersect.iyi" \
  '    if (t1.is_a?(UnionMetaclassType) && metaclass_or_class?(t2)) || (t2.is_a?(UnionMetaclassType) && metaclass_or_class?(t1))' \
  '    if false' \
  -- check_port_fn union_class_and_chain_order_port
mutate_compiler_source "a class below a generic instance is a restriction of every generic class above" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return subtype_of?(other) unless other.is_a?(GenericClassType)' \
  '    return subtype_of?(other)' \
  -- check_port_fn union_class_and_chain_order_port
mutate_compiler_source "a generic written with a name declared further down is ordered as one that was looked up" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  ' || writes_undeclared?(generic, owner)' \
  '' \
  -- check_port_fn union_class_and_chain_order_port
mutate_compiler_source "a loop keeps what it learned from a read narrower than the closed-over variable" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @loop_hints[id] = settled unless @closured_lists > 0 && ClosuredHints.active.widened_since?(@closured_list_mark)' \
  '    @loop_hints[id] = settled' \
  -- check_port_fn typeof_rows_port
mutate_compiler_source "the passes of a list with closed-over variables keep no loop hint" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @loop_hints.clear if @loop_hint_depth == 0 && @closured_lists == 0' \
  '    @loop_hints.clear if @loop_hint_depth == 0' \
  -- check_port_fn typeof_rows_port
mutate_compiler_source "a proc is not read as a union it is a member of" \
  "$REPO/src/compiler/lower/cast.iyi" \
  '  if from_type.is_a?(ProcInstanceType) && to_type.is_a?(MixedUnionType) && from_type.implements?(to_type)' \
  '  if false' \
  -- check_port_fn typeof_rows_port
mutate_compiler_source "an instance nothing allocates has a test typed again" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $' &&\n          @program.allocated_classes.includes?(sub.object_id)' \
  '' \
  -- check_port_fn typeof_rows_port
mutate_compiler_source "an instance is made of an alias declared below the def that names it" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  ' && !owner.program.unlooked_generics.includes?(written.object_id)' \
  '' \
  -- check_port_fn typeof_rows_port
mutate_compiler_source "a cast nothing of the object is yet has the generic for its type" \
  "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '  return false if filtered.nil? && (bare_generic_trait?(to_type)' \
  '  return false if false && (bare_generic_trait?(to_type)' \
  -- check_port_fn typeof_rows_port
mutate_compiler_source "a recursive alias met in its own value is looked up again" \
  "$REPO/src/compiler/types/lookup.iyi" \
  '    if alias_type.resolving?' \
  '    if false' \
  -- check_port_fn union_class_and_chain_order_port
mutate_compiler_source "two tuples that print alike share one def instance" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'    marks = hierarchy_marks(true)\n    marks.empty? ? full_name : full_name + marks' \
  '    full_name' \
  -- check_port_fn tuple_hierarchy_port
mutate_compiler_source "two tuples that print alike are one to a closure and to a recursion" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'    marks = hierarchy_marks(false)\n    marks.empty? ? full_name : full_name + marks' \
  '    full_name' \
  -- check_port_fn tuple_hierarchy_port
mutate_compiler_source "a union that holds a tuple of a class is copied where it holds one of the hierarchy" \
  "$REPO/src/compiler/types/indirection.iyi" \
  '    type.flow_name == other.flow_name' \
  '    true' \
  -- check_port_fn tuple_hierarchy_port
mutate_compiler_source "two types that print alike share the byte that says where an object has its type id" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '  name = "#{t.flow_name}:headed"' \
  '  name = "#{t.full_name}:headed"' \
  -- check_port_fn tuple_hierarchy_port
mutate_compiler_source "two types that print alike have one type id" \
  "$REPO/src/compiler/lower/type_id.iyi" \
  $'    end\n    type.flow_name\n' \
  $'    end\n    type.full_name\n' \
  -- check_port_fn tuple_hierarchy_port
mutate_compiler_source "two tuples that print alike are one type to a variable" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    self.is_a?(TypeParameterType) == other.is_a?(TypeParameterType) && hierarchy_marks(false) == other.hierarchy_marks(false)' \
  '    self.is_a?(TypeParameterType) == other.is_a?(TypeParameterType)' \
  -- check_port_fn tuple_hierarchy_port
mutate_compiler_source "a class variable of an imported file is the class it is declared with, and no class below it" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      resolved = declared_ivar_type?(dc.restriction, dc.owner, true) || lookup_type_node(dc.restriction, dc.owner)' \
  '      resolved = remove_alias(lookup_type_node(dc.restriction, dc.owner))' \
  -- check_port_fn imported_class_var_port
mutate_compiler_source "a class variable of an imported file is the alias it is declared with" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      resolved = declared_ivar_type?(dc.restriction, dc.owner, true) || lookup_type_node(dc.restriction, dc.owner)' \
  '      resolved = lookup_type_node(dc.restriction, dc.owner)' \
  -- check_port_fn imported_class_var_port
mutate_compiler_source "the larger of two signed numbers is the smaller" \
  "$REPO/src/compiler/lower/lib_intrinsics.iyi" \
  '  when "smax"       then larger(low, IntPredicate::SGT, x, values[1])' \
  '  when "smax"       then larger(low, IntPredicate::SLT, x, values[1])' \
  -- check_port_fn lib_intrinsics_port
mutate_compiler_source "the pair an overflow intrinsic gives is not stored into the tuple" \
  "$REPO/src/compiler/lower/call.iyi" \
  $'    store_aligned(low, low.builder.extract_value(pair, i), field)\n' \
  '' \
  -- check_port_fn lib_intrinsics_port
mutate_compiler_source "what llvm.expect answers is the value said to be likely" \
  "$REPO/src/compiler/lower/lib_intrinsics.iyi" \
  '  when "expect", "expect.with.probability" then x' \
  '  when "expect", "expect.with.probability" then values[1]' \
  -- check_port_fn lib_intrinsics_port
mutate_compiler_source "llvm.stacksave reads no stack pointer" \
  "$REPO/src/compiler/lower/lib_intrinsics.iyi" \
  '    written_asm(low, x86 ? "movq %rsp, $0" : "mov $0, sp", "=r", types.ptr(0), params, values)' \
  '    low.builder.const_null(types.ptr(0))' \
  -- check_port_fn processor_intrinsics_port
mutate_compiler_source "a name that is not lowered is refused in a branch that never runs" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      cleanup_refuse(node, "the lib fun #{found.name} binds' \
  '      refuse_live(node, "the lib fun #{found.name} binds' \
  -- check_port_fn intrinsic_dead_port
mutate_compiler_source "the analysis takes any llvm name, and check says nothing" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    refuse_unlowered_intrinsic(node, target)\n' \
  '' \
  -- check_port_fn intrinsic_refused_port
mutate_compiler_source "an object given to a C struct's field is stored as it is" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '    if converted = low.analysed.expansions[target.body]?' \
  '    if false && (converted = low.analysed.expansions[target.body]?)' \
  -- check_port_fn c_conversion_port
mutate_compiler_source "a generic object given to C has no to_unsafe" \
  "$REPO/src/compiler/semantic/lib_call.iyi" \
  $'    type = type.generic_type if type.is_a?(GenericInstanceType)\n' \
  '' \
  -- check_port_fn c_conversion_port
mutate_compiler_source "a size read as a type argument is not asked again" \
  "$REPO/src/compiler/compiler.iyi" \
  $'        typed.visitor.refuse_grown_sizes\n' \
  '' \
  -- check_port_fn measured_arguments_port
mutate_compiler_source "a sizeof in a variable's declared type is taken" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  $'        program.refuse_written_sizes(pi.restriction)\n' \
  '' \
  -- check_port_fn measured_arguments_port
mutate_compiler_source "the size of an object as a type argument is a reference's" \
  "$REPO/src/compiler/semantic/type_nodes.iyi" \
  'exp, measure = node.exp, TypeMeasure::InstanceSize' \
  'exp = node.exp' \
  -- check_port_fn measured_arguments_port
mutate_compiler_source "a class under an alias of an instance does not take the instance" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      if named.is_a?(AliasType) && (instance = @program.written_ancestor?(named))' \
  '      if false && named.is_a?(AliasType) && (instance = @program.written_ancestor?(named))' \
  -- check_port_fn alias_parents_port
mutate_compiler_source "every include of a generic module is the first one written's" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  'pending[pending.size - 1 - later].node' \
  'pending[0].node' \
  -- check_port_fn alias_parents_port
mutate_compiler_source "macro finished in an enum has no scope to be read in" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'  return ClassDef.new(path, expansion) if scope.is_a?(EnumType)\n' \
  '' \
  -- check_port_fn nested_finished_port
mutate_compiler_source "a field another lib declares is named as this one reads it" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'      if other_lib\n' \
  $'      if false && other_lib\n' \
  -- check_port_fn c_struct_other_lib_port
mutate_compiler_source "every later scope of another type is refused" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        if @scope_read_blocks.has_key?(blk) && (scope_type.nil? ||' \
  '        if @block_with_scopes.has_key?(blk) && (scope_type.nil? ||' \
  -- check_port_fn yield_scope_unread_port
mutate_compiler_source "a macro does not know a superclass that is an instance" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      named.written = type.program.closed_names(' \
  '      false && type.program.closed_names(' \
  -- check_port_fn macro_type_links_port
mutate_compiler_source "the types that include an instance are listed the last one first" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'      listed = in_written_order(generic, listed)\n' \
  '' \
  -- check_port_fn macro_type_links_port
mutate_compiler_source "what a defer's cleanup wrote is lost to the code behind it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'        if type = after_cleanup[name]?\n          @vars[name] = type' \
  $'        if type = after_cleanup[name]?\n          nil' \
  -- check_port_fn defer_left_port
mutate_compiler_source "what a block in a defer's cleanup wrote is lost to the code behind it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'        if flow = @vars[name]?\n          @vars[name] = @program.type_merge(flow, type)' \
  $'        if flow = @vars[name]?\n          nil' \
  -- check_port_fn defer_left_port
mutate_compiler_source "a pointer to a local is to its class alone" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    whole = hierarchy_of(held)\n' \
  $'    whole = held\n' \
  -- check_port_fn pointer_hierarchy_port
mutate_compiler_source "a local whose address is taken is read as its class" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'        t = hierarchy_of(t, (first = param_type?(node.name)) && first.object_id == t.object_id ? classes : nil)\n        @vars[node.name] = t\n' \
  '' \
  -- check_port_fn pointer_hierarchy_port
mutate_compiler_source "a local given an object of a class below holds none of its own through a pointer" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      @vars[name] = hierarchy_of(flow, classes)\n' \
  $'      @vars[name] = hierarchy_of(flow)\n' \
  -- check_port_fn pointer_hierarchy_port
mutate_compiler_source "a closure reads a local of its def by another name than the pointer to it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    written = typing_def' \
  '    written = @current_def' \
  -- check_port_fn pointer_hierarchy_port
mutate_compiler_source "a pointer to a local of a generic class is to that class alone" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    named = type.is_a?(GenericClassInstanceType) ? type.generic_type : type\n' \
  $'    named = type\n' \
  -- check_port_fn pointer_hierarchy_port
mutate_compiler_source "a pointer to a class object is to that class alone" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      return whole.is_a?(VirtualType) && whole.object_id != type.instance_type.object_id ? whole.metaclass : type\n' \
  $'      return type\n' \
  -- check_port_fn pointer_hierarchy_port
mutate_compiler_source "a tuple that takes no class below its own is refused by the compiler's own names" \
  "$REPO/src/compiler/lower/cast.iyi" \
  '  if !target.is_a?(VirtualType) && TypeQueries.reference_like?(target) && TypeQueries.reference_like?(given) && given.subtype_of?(target)' \
  '  if false' \
  -- check_port_fn tuple_class_refused_port
mutate_compiler_source "a pointer to a local that may be Nil is to its class alone" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return wider ? type_node_system(@program).type_merge(members) : type' \
  '      return type' \
  -- check_port_fn pointer_hierarchy_port
mutate_compiler_source "a name an && is the first to set is truthy behind it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          assigned.pos[name] = TypeFilterSpec.new("is_a", left)' \
  '          assigned.pos[name] = TypeFilterSpec.new("truthy")' \
  -- check_port_fn and_names_port
mutate_compiler_source "a closure keeps a local whose address is taken as its class" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  'held << seen[1] if of_hierarchy?(seen[1]) && held.none? { |type| type.flow_name == seen[1].flow_name }' \
  'held.size' \
  -- check_port_fn pointer_hierarchy_port
mutate_compiler_source "a cleanup with a block forgets the path that leaves a variable unset" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          @vars[name] = left ? @program.type_merge(left, type) : type' \
  '          @vars[name] = type' \
  -- check_port_fn defer_left_port
mutate_compiler_source "a variable first set behind a defer has not what a block of the cleanup wrote" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      swap.block_writes.each do |name, type|\n        if flow = @vars[name]?' \
  $'      swap.block_writes.each do |name, type|\n        next unless before_body.has_key?(name)\n        if flow = @vars[name]?' \
  -- check_port_fn defer_left_port
mutate_compiler_source "a variable only a block of the cleanup sets on this path is nil behind it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          @vars[name] = @program.type_merge(type, @program.nil_type)' \
  '          nil' \
  -- check_port_fn defer_left_port
mutate_compiler_source "a task's loop that no value enters is asked for its types" \
  "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '        if cleanup_status(@visitor, loop_node.cond) == -1' \
  '        if false' \
  -- check_port_fn spawn_folded_loop_port
mutate_compiler_source "a proc that calls itself by name in its own def is no proc the walk knows" \
  "$REPO/src/compiler/semantic/share_reach.iyi" \
  '        type = @reach.typed_for?(home)' \
  '        type = nil.as(Type?)' \
  -- check_port_fn spawn_proc_call_port
mutate_compiler_source "what a proc literal gives is its written answer or nothing" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  ' && !TypeQueries.virtual_type(@program.remove_alias(bt)).subtype_of?(@program.remove_alias(rt))' \
  '' \
  -- check_port_fn proc_literal_module_port
mutate_compiler_source "a new with a double splat hands its named arguments on by position" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  ' || !definition.double_splat.nil? || node.args.size != definition.args.size)' \
  ' || node.args.size != definition.args.size) && definition.double_splat.nil?' \
  -- check_port_fn new_double_splat_port
mutate_compiler_source "a module's own defs of a name hide an import's that takes the call" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    beyond_class = call_node.obj.nil? && scope_fallback && walk != ArmWalk::Own' \
  '    beyond_class = call_node.obj.nil? && scope_fallback && walk != ArmWalk::Own && levels.empty?' \
  -- check_port_fn import_beside_own_port
mutate_compiler_source "a read of a variable a path never assigned does not give it Nil" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '      held << program.nil_type if @read_nil' \
  '      nil' \
  -- check_port_fn closure_unassigned_port
mutate_compiler_source "a read that finds a closure's variable unassigned does not give it Nil" \
  "$REPO/src/compiler/semantic/closured_hints.iyi" \
  '    if flow && flow.nilable? && (open = @open_reads[key]?)' \
  '    if false && flow && (open = @open_reads[key]?)' \
  -- check_port_fn closure_unassigned_port
mutate_compiler_source "a closure's read that takes the writes behind it keeps a Nil to itself" \
  "$REPO/src/compiler/semantic/closured_hints.iyi" \
  '    if flow && flow.nilable? && (open = @open_reads[key]?)' \
  '    if flow && !@reads.has_key?(key) && flow.nilable? && (open = @open_reads[key]?)' \
  -- check_port_fn closure_unassigned_port
mutate_compiler_source "a class that is a generic's argument in a generic class's def is that class alone" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '            # Held as its virtual type, as the same text outside a generic def is.
            args << TypeQueries.virtual_type(arg.as(Type))' \
  '            args << arg.as(Type)' \
  -- check_port_fn bound_arguments_port
mutate_compiler_source "what a kept block answers is the class an alias names, and none below it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return TypeQueries.virtual_type(@program.remove_alias_if_simple(quiet))' \
  '      return TypeQueries.virtual_type(quiet)' \
  -- check_port_fn block_alias_output_port
mutate_compiler_source "a def of a module included twice reads the last one's names" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '              arm.kept_bound ||= names' \
  '              nil' \
  -- check_port_fn module_twice_port
mutate_compiler_source "a call on a union types one def of a module included twice once" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    level && key ? "#{key}|through=#{level.full_name}" : key' \
  '    key' \
  -- check_port_fn module_twice_port
mutate_compiler_source "a class that extends a module twice asks the last one alone" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          if !level.is_a?(GenericModuleInstanceType) && defining' \
  '          if defining' \
  -- check_port_fn module_twice_port
mutate_compiler_source "what a class above extends is read at the arguments of the receiver" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'yield parent, generic_of ? holder : ArgRestriction.superclass_of(holder)' \
  'yield parent, generic_of ? holder : holder' \
  -- check_port_fn module_twice_port
mutate_compiler_source "an instance of a generic module has not what the module extends" \
  "$REPO/src/compiler/types/types.iyi" \
  $'    parents.clear\n    parents << instance_type.generic_type.as(ModuleType).metaclass\n  end\n\n  def generic_instance_type : GenericModuleInstanceType' \
  $'  end\n\n  def generic_instance_type : GenericModuleInstanceType' \
  -- check_port_fn module_twice_port
mutate_compiler_source "one of several class objects has no class method" \
  "$REPO/src/compiler/types/filtering.iyi" \
  '    has_def?(type.devirtualize, name, Set(UInt64).new)' \
  '    has_def?(type, name, Set(UInt64).new)' \
  -- check_port_fn class_objects_port
mutate_compiler_source "the class object of a generic instance with none below it is passed over" \
  "$REPO/src/compiler/types/filtering.iyi" \
  'TypeQueries.metaclass_of(TypeQueries.virtual_type(sub))' \
  'TypeUnification.metaclass_of(TypeQueries.virtual_type(sub))' \
  -- check_port_fn class_objects_port
mutate_compiler_source "a class method of a class below is not asked for" \
  "$REPO/src/compiler/lower/call.iyi" \
  '  t.is_a?(VirtualMetaclassType) && !TypeFiltering.class_objects_answering(t, name).empty? ? nil : false' \
  '  false' \
  -- check_port_fn class_objects_port
mutate_compiler_source "a class method called on one of several class objects takes no type parameter" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    if binding.is_a?(VirtualMetaclassType) && binding' \
  '    if false && binding.is_a?(VirtualMetaclassType) && binding' \
  -- check_port_fn class_objects_port
mutate_compiler_source "one of several generic class objects allocates the class above" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      if self.is_a?(NonGenericClassType) || self.is_a?(GenericClassType)' \
  '      if self.is_a?(NonGenericClassType)' \
  -- check_port_fn class_objects_port
mutate_compiler_source "a bare call in the body of a type is lowered once for all types" \
  "$REPO/src/compiler/lower/call.iyi" \
  '        class_owner = body_class(low)' \
  '        nil' \
  -- check_port_fn body_statements_port
mutate_compiler_source "a bare call in the body of a type that asks its argument has no type" \
  "$REPO/src/compiler/lower/call.iyi" \
  '  elsif body = body_class(low)' \
  '  elsif body = nil.as(ModuleType?)' \
  -- check_port_fn body_statements_port
mutate_compiler_source "nothing is allocated in the body of a type" \
  "$REPO/src/compiler/lower/call.iyi" \
  '      owner = low.current_context.type || body_class(low)' \
  '      owner = low.current_context.type' \
  -- check_port_fn body_statements_port
mutate_compiler_source "a proc in the body of a type is of no type" \
  "$REPO/src/compiler/lower/proc.iyi" \
  '  frame = low.current_context.type || body_class(low)' \
  '  frame = low.current_context.type' \
  -- check_port_fn body_statements_port
mutate_compiler_source "a statement of a class body runs before the program" \
  "$REPO/src/compiler/compiler.iyi" \
  '    !declaration?(exp)' \
  '    false' \
  -- check_port_fn body_order_port
mutate_compiler_source "a local of a class body is set before the program runs" \
  "$REPO/src/compiler/compiler.iyi" \
  '      return !exp.as(Assign).target.is_a?(InstanceVar)' \
  '      return exp.as(Assign).target.is_a?(Path) || exp.as(Assign).target.is_a?(ClassVar)' \
  -- check_port_fn body_order_port
mutate_compiler_source "a local declared in a class body is set before the program runs" \
  "$REPO/src/compiler/compiler.iyi" \
  '      return declared.var.is_a?(Var) || !declared.var.is_a?(InstanceVar) && !declared.value.nil?' \
  '      return !declared.var.is_a?(InstanceVar) && !declared.var.is_a?(Var) && !declared.value.nil?' \
  -- check_port_fn body_order_port
mutate_compiler_source "a statement of a trait's body is of no type" \
  "$REPO/src/compiler/lower/lower.iyi" \
  '    entered = type_body_enter(low, node.as(TraitDef).name)' \
  '    entered = false' \
  -- check_port_fn body_traits_port
mutate_compiler_source "a statement of an impl's body is of no type to the lowering" \
  "$REPO/src/compiler/lower/lower.iyi" \
  '    entered = impl_body_enter(low, node.as(ImplDef))' \
  '    entered = false' \
  -- check_port_fn body_traits_port
mutate_compiler_source "a statement of an impl's body is of the program" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if target = impl_target(node)
      @current_type = target' \
  '    if false
      nil' \
  -- check_port_fn body_traits_port
mutate_compiler_source "a statement of an impl's body is dropped" \
  "$REPO/src/compiler/compiler.iyi" \
  '      top_level << node if type_body_runs?(node.as(ImplDef).body)' \
  '      nil' \
  -- check_port_fn body_traits_port
mutate_compiler_source "a statement of a trait in a class runs before the program" \
  "$REPO/src/compiler/compiler.iyi" \
  '    return type_body_runs?(exp.as(TraitDef).body) if exp.is_a?(TraitDef)' \
  '    nil' \
  -- check_port_fn body_traits_port
mutate_compiler_source "a statement of an impl in a class runs before the program" \
  "$REPO/src/compiler/compiler.iyi" \
  '    return type_body_runs?(exp.as(ImplDef).body) if exp.is_a?(ImplDef)' \
  '    nil' \
  -- check_port_fn body_traits_port
mutate_compiler_source "a constant of a trait calls no class method of the trait" \
  "$REPO/src/compiler/lower/call.iyi" \
  ' || ct.is_a?(TraitType) || ct.is_a?(NoReturnType)' \
  ' || ct.is_a?(NoReturnType)' \
  -- check_port_fn body_traits_port
mutate_compiler_source "a proc of a trait's body chooses among its class methods by the trait's own type" \
  "$REPO/src/compiler/lower/call.iyi" \
  'context_type.is_a?(EnumType) || context_type.is_a?(TraitType) ||' \
  'context_type.is_a?(EnumType) ||' \
  -- check_port_fn body_traits_port
mutate_compiler_source "a proc of a generic class's body chooses among its class methods by no type" \
  "$REPO/src/compiler/lower/call.iyi" \
  ' || context_type.is_a?(GenericClassType) || context_type.is_a?(GenericModuleType)) && !context_type' \
  ') && !context_type' \
  -- check_port_fn body_locals_port
mutate_compiler_source "a trait's class object is one of its implementers" \
  "$REPO/src/compiler/lower/call.iyi" \
  '    runtime_type = low.current_context.vars["self"]? ? TypeIndirection.remove_indirection(context_type) : context_type' \
  '    runtime_type = TypeIndirection.remove_indirection(context_type)' \
  -- check_port_fn body_traits_port
mutate_compiler_source "a class method a trait calls is asked of its implementers" \
  "$REPO/src/compiler/lower/call.iyi" \
  '    return if low.current_context.vars["self"]?.nil? && targets.all?' \
  '    return if false && targets.all?' \
  -- check_port_fn body_traits_port
mutate_compiler_source "a proc in the body of a trait is of no type" \
  "$REPO/src/compiler/lower/proc.iyi" \
  '  elsif (frame.is_a?(GenericModuleType) || frame.is_a?(TraitType)) && low' \
  '  elsif frame.is_a?(GenericModuleType) && low' \
  -- check_port_fn body_traits_port
mutate_compiler_source "a number does not fit a union beside a free name it does not write" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    return true if free.empty? || system.nil? || !FreeBindings.mentions?(node, free)' \
  '    return true if free.empty? || system.nil?' \
  -- check_port_fn free_beside_number_port
mutate_compiler_source "a tuple's body over the caller's pointer needs a mark of its own" \
  "$REPO/src/compiler/semantic/unsafe_check.iyi" \
  '!owner.is_a?(PointerInstanceType) && pointer_in?(owner)' \
  '!owner.is_a?(PointerInstanceType) && owner.type_vars.values.any? { |held| pointer_in?(held) }' \
  -- check_port_fn unsafe_tuples_port
mutate_compiler_source "the sign of an Int128 is asked at 64 bits" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '    bias = t1.bytes == 16 ?' \
  '    bias = false ?' \
  -- check_port_fn integer_overflow_port
mutate_compiler_source "a smaller integer right of a wider one is refused" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return true if integer_operand_fits?(node.name, obj_type, arg_type)' \
  '    return true if false' \
  -- check_port_fn integer_operands_port
mutate_compiler_source "a smaller integer right of a union is refused" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'rights.any? { |right| !integer_operand_fits?(node.name, left, right) }' \
  'rights.any? { |right| left.object_id != right.object_id }' \
  -- check_port_fn integer_operands_port
mutate_compiler_source "a sum of two signs is refused" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      NumericAutocast.integer_bits(right) <= NumericAutocast.integer_bits(left)' \
  '      integer_holds?(left, right)' \
  -- check_port_fn integer_overflow_port
mutate_compiler_source "a sum takes a wider right side" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      NumericAutocast.integer_bits(right) <= NumericAutocast.integer_bits(left)' \
  '      true' \
  -- check_port_fn integer_refused_port
mutate_compiler_source "every operator takes two signs" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      integer_holds?(left, right)' \
  '      NumericAutocast.integer_bits(right) <= NumericAutocast.integer_bits(left)' \
  -- check_port_fn integer_refused_port
mutate_compiler_source "a signed integer holds the unsigned one of its width" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'held_bits <= bits : signed && held_bits < bits' \
  'held_bits <= bits : signed && held_bits <= bits' \
  -- check_port_fn integer_refused_port
mutate_compiler_source "an unsigned integer holds a smaller signed one" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'held_bits <= bits : signed && held_bits < bits' \
  'held_bits <= bits : held_bits < bits' \
  -- check_port_fn integer_refused_port
mutate_compiler_source "an integer of any width fits" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'signed == integer_kind(held).signed? ? held_bits <= bits' \
  'signed == integer_kind(held).signed? ? held_bits > 0' \
  -- check_port_fn integer_refused_port
if [[ "$PORT_TARGET" == x86_64* ]]; then
  mutate_compiler_source ".p2align counts from the start of the asm" \
    "$REPO/src/compiler/native/amd64/encode_fn.iyi" \
    'assemble_att(body.template, names, here)' \
    'assemble_att(body.template, names)' \
    -- check_port_fn asm_align_port
  mutate_compiler_source "an address of a label forgets the bytes behind it" \
    "$REPO/src/compiler/native/amd64/asm.iyi" \
    '    delta = target + j.more - (j.field + j.size.to_i64)' \
    '    delta = target - (j.field + j.size.to_i64)' \
    -- check_port_fn asm_align_port
fi
mutate_compiler_source "a constant is of no type in what its value reaches" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        if early = c.early_type || written_const_type(c)' \
  '        if early = c.early_type' \
  -- check_port_fn constant_in_its_value_port
mutate_compiler_source "a constant is told of what its number is, not of what it is declared" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      if written = const.declared_type' \
  '      if false && (written = const.declared_type)' \
  -- check_port_fn constant_in_its_value_port
mutate_compiler_source "a constant typed inside a recursion is not typed again" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      elsif !unsettled_const?(c) && (c.typing' \
  '      elsif (c.typing' \
  -- check_port_fn constant_in_its_value_port
mutate_compiler_source "a def a constant's value calls keeps the call that had no type in the recursion around it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      elsif !unsettled_const?(c) && (c.typing' \
  '      elsif (c.typing' \
  -- check_port_fn constant_through_a_def_port
mutate_compiler_source "a proc in a constant typed inside a recursion keeps its type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return unless typed_in_passes? || @speculation.const_typing > 0
    walk =' \
  '    return unless typed_in_passes?
    walk =' \
  -- check_port_fn constant_in_its_value_port
mutate_compiler_source "a kept block in a constant typed inside a recursion keeps its type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return unless typed_in_passes? || @speculation.const_typing > 0
    if b = block' \
  '    return unless typed_in_passes?
    if b = block' \
  -- check_port_fn constant_in_its_value_port
mutate_compiler_source "a constant is told of a class without its subclasses" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      type = TypeQueries.virtual_type(type)' \
  '      nil' \
  -- check_port_fn constant_in_its_value_port
mutate_compiler_source "super in a dead branch asks for the type of its arguments" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    node.args.any? { |arg| child_type(arg).nil? } ||' \
  '    false && node.args.any? { |arg| child_type(arg).nil? } ||' \
  -- check_port_fn dead_super_port
mutate_compiler_source "super in a dead branch asks for the type of a named argument" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  ' || !named.nil? && named.any? { |arg| child_type(arg.value).nil? }' \
  '' \
  -- check_port_fn dead_super_port
mutate_compiler_source "what is found in another file is taken for typed" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '      @facts.analyse_program(node) unless @facts.alone' \
  '      @facts.analyse_program(node)' \
  -- check_port_fn other_body_captured_port
mutate_compiler_source "what is found in a constant's value is taken for typed" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '    @facts.analyse_program(value) unless @in_typeof || @facts.alone' \
  '    @facts.analyse_program(value) unless @in_typeof' \
  -- check_port_fn first_value_captured_port
mutate_compiler_source "a local only an unreached path of a type's body sets has no place" \
  "$REPO/src/compiler/lower/locals.iyi" \
  '    return false if node.is_a?(Block) || node.is_a?(Def)' \
  '    return false if node.is_a?(ClassDef) || node.is_a?(ModuleDef) || node.is_a?(Block) || node.is_a?(Def)' \
  -- check_port_fn unset_locals_port
mutate_compiler_source "the first value of a trait's class variable shares its locals with the body" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      collect_initializers(node.as(TraitDef).body, t, ivars, owners, cvars) if t.is_a?(TraitType)' \
  '      nil' \
  -- check_port_fn trait_class_variables_port
mutate_compiler_source "the first value of a class variable in an impl shares its locals with the body" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        collect_initializers(node.as(ImplDef).body, target, ivars, owners, cvars)' \
  '        nil' \
  -- check_port_fn trait_class_variables_port
mutate_compiler_source "the body of an impl stands in no type where the program does not import its class" \
  "$REPO/src/compiler/lower/lower.iyi" \
  '    entered = impl_body_enter(low, node.as(ImplDef))' \
  '    entered = (t = node.as(ImplDef).target).is_a?(Path) && type_body_enter(low, t)' \
  -- check_port_fn trait_class_variables_port
mutate_compiler_source "a block that ends in what has no type captures nothing" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  ' || TypedPart.in?(@visitor, node.body)' \
  '' \
  -- check_port_fn untyped_code_port
mutate_compiler_source "a new that keeps its block is named after the instance" \
  "$REPO/src/compiler/lower/call.iyi" \
  '      func = target_def_fun(low, def_node, self_type, arg_types, ret, class_owner, name_owner)' \
  '      func = target_def_fun(low, def_node, self_type, arg_types, ret, class_owner)' \
  -- check_port_fn kept_block_class_port
mutate_compiler_source "a kept block gives the one class its value was made of" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'result_type = resolved_output || TypeQueries.virtual_type(bt)' \
  'result_type = resolved_output || bt' \
  -- check_port_fn kept_block_class_port
mutate_compiler_source "a symbol as a default has the type written for its parameter" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        node.value = member.as(Path)
        return type_of(member.as(Path))' \
  '        node.value = member.as(Path)
        return allowed_type' \
  -- check_port_fn symbol_member_port
mutate_compiler_source "the assignment of a symbol gives the type its field was declared with" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      assign.value = member.as(Path)
      return type_of(member.as(Path))' \
  '      assign.value = member.as(Path)
      return declared' \
  -- check_port_fn symbol_member_port
mutate_compiler_source "a symbol is the enum's member where the type takes a symbol" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '  return nil if members.any? { |member| member.full_name == "Symbol" }' \
  '  nil' \
  -- check_port_fn symbol_member_port
mutate_compiler_source "two defs that yield to a block are not settled where a third keeps it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'targets.all? { |target| target.definition.uses_block_arg? }' \
  'targets.any? { |target| target.definition.uses_block_arg? }' \
  -- check_port_fn kept_and_yielded_port
mutate_compiler_source "a def that keeps a block shares its body with the one that yields to it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                block_body = block_body.clone if parted' \
  '' \
  -- check_port_fn kept_and_yielded_own_port
mutate_compiler_source "a copied def is keyed by what the call holds, not by what it is given" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    given = origin.calls_super? || @program.inherited_copy?(origin)' \
  '    given = origin.calls_super?' \
  -- check_port_fn struct_family_port
mutate_compiler_source "a super's def has an instance of its own for a union" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    given = origin.calls_super?' \
  '    given = false' \
  -- check_port_fn super_union_port
mutate_compiler_source "what follows a loop that only a return leaves is refused" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      @flow_dead = @narrowed_out' \
  '      nil' \
  -- check_port_fn untyped_code_port
mutate_compiler_source "a block that ends in a defer has no type to end in" \
  "$REPO/src/compiler/lower/helpers.iyi" \
  '  when ExceptionHandler    then [node.body]
' \
  '' \
  -- check_port_fn untyped_code_port
mutate_compiler_source "responds_to? of what has no type is asked" \
  "$REPO/src/compiler/lower/lower.iyi" \
  '    return codegen_node(low, responds.obj) if low.analysed.type_of?(responds.obj).nil? && reads_untyped_local?(low, responds.obj)
' \
  '' \
  -- check_port_fn untyped_code_port
mutate_compiler_source "a condition is decided by responds_to? of what has no type" \
  "$REPO/src/compiler/lower/lower.iyi" \
  '  if cond_node.is_a?(RespondsTo) && low.analysed.type_of?(cond_node.as(RespondsTo).obj)' \
  '  if cond_node.is_a?(RespondsTo)' \
  -- check_port_fn untyped_code_port
mutate_compiler_source "sizeof of what has no type has one" \
  "$REPO/src/compiler/lower/helpers.iyi" \
  '  when SizeOf              then [node.exp] of ASTNode
' \
  '' \
  -- check_port_fn untyped_code_port
mutate_compiler_source "a variable read of what has no type has one" \
  "$REPO/src/compiler/lower/helpers.iyi" \
  '  when ReadInstanceVar     then [node.obj] of ASTNode
' \
  '' \
  -- check_port_fn untyped_code_port
mutate_compiler_source "a variable of what has no type is read" \
  "$REPO/src/compiler/lower/lower.iyi" \
  '    return codegen_node(low, read.obj) if owner_opt.nil? && reads_untyped_local?(low, read.obj)
' \
  '' \
  -- check_port_fn untyped_code_port
mutate_compiler_source "a generic superclass's own type variable has no class" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    elsif bound.is_a?(TypeParameterType)
      # The' \
  '    elsif bound.is_a?(TypeParameterType) && strict
      # The' \
  -- check_port_fn generic_superclass_port
mutate_compiler_source "a cast in a closure is judged in the pass that met it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '(@speculation.depth == 0 || closured)' \
  '@speculation.depth == 0' \
  -- check_port_fn cast_in_closure_port
mutate_compiler_source "a cast in a closure outlives the pass that was thrown away" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          next unless live.includes?(home.object_id)' \
  '          nil' \
  -- check_port_fn cast_in_closure_port
mutate_compiler_source "a cast in a closure of a def no code had reached keeps the type it was met with" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        if check.late && (cast = check.node).is_a?(Cast)' \
  '        if false && (cast = check.node).is_a?(Cast)' \
  -- check_port_fn cast_in_closure_port
mutate_compiler_source "a captured local of a type's body is typed once" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'node.is_a?(Def) || node.is_a?(FunDef) || node.is_a?(LibDef) || node.is_a?(Macro) || node.is_a?(EnumDef)' \
  'node.is_a?(Def) || node.is_a?(FunDef) || node.is_a?(LibDef) || node.is_a?(Macro) || node.is_a?(EnumDef) || node.is_a?(ClassDef)' \
  -- check_port_fn body_locals_port
# No proof that a read with no position key (ClosuredHints.key) finds its variable unset (closures.iyi, `read_nil`): what a
# macro writes has a key of its own (ClosuredHints.macro_key), so the reads left without one are of the normalizer's
# temporaries, which are assigned before they are read. No program tells the rule apart.
mutate_compiler_source "a function of a module's file does not find its class methods bare" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return true if meta.defs[name]?' \
  '    return false if meta.defs[name]?' \
  -- check_port_fn class_functions_port
mutate_compiler_source "a function of a module's file does not find what the file extends bare" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    meta.parents.any? { |parent| parent.object_id != unit.object_id && TypeFiltering.has_def?(parent, name) }' \
  '    false' \
  -- check_port_fn class_functions_port
mutate_compiler_source "a class method of a module's file is the file's own unless it is pub" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    if node.receiver.nil? && iyi_unexported?(@current_type, node.visibility)' \
  '    if iyi_unexported?(@current_type, node.visibility)' \
  -- check_port_fn class_functions_port
mutate_compiler_source "self in a function of a module's file is the module" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    type.is_a?(NonGenericModuleType) && type.iyi_unit ? type.metaclass : type' \
  '    type' \
  -- check_port_fn class_functions_port
mutate_compiler_source "there is no self in the body of a type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      if sc = scope_self || in_body' \
  '      if sc = scope_self' \
  -- check_port_fn class_functions_port
mutate_compiler_source "the class object of a generic below is not below that of its parent" \
  "$REPO/src/compiler/types/types.iyi" \
  '    above.is_a?(GenericClassInstanceType) && above.metaclass.subtype_of?(other)' \
  '    false' \
  -- check_port_fn class_objects_port
mutate_compiler_source "the class object of a module's instance is below that of a module it includes" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    if @program.written_restriction? && self.is_a?(MetaclassType)' \
  '    if self.is_a?(MetaclassType)' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_module_object_refused.iyi" --prelude
mutate_compiler_source "a yield's result is not restricted by the metaclass written for it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                  @program.written_restriction = !out_node.is_a?(Path)' \
  '                  @program.written_restriction = false' \
  -- check_port_fn typing_port written_restrictions
# No proof for the same flag on a proc's return (restrictions.iyi restrict_proc): `-> X.class` is restricted by the
# instance types (restrict_metaclass), so only a block's output reaches the metaclass line, which the proof above breaks.
mutate_compiler_source "the new of a generic class has no access to an initialize below" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    descends?(from, to) || descends?(to, from) || same_namespace?(from, to)' \
  '    same_namespace?(from, to)' \
  -- check_port_fn class_objects_port
mutate_compiler_source "a name inside an argument of an include is looked up outside the class" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  'argument = named_at_include(argument, owner, written, entry) if entry && !argument.is_a?(Path)' \
  'nil' \
  -- check_port_fn include_names_port
mutate_compiler_source "what an extend names is not looked up in the class" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    @instance_type.as?(ModuleType) || self
' \
  '    self
' \
  -- check_port_fn include_names_port
mutate_compiler_source "a class declared below a superclass takes the name in its argument" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  'pending.names.each { |path, type, argument| keep_name(path, type, lookup_type_path_any?(path, parent_argument_scope(argument, owner, pending.node))) }' \
  'nil' \
  -- check_port_fn include_names_port
mutate_compiler_source "a class of its own takes the name in the argument of its superclass" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  'lookup_type_path_any?(path, parent_argument_scope(argument, owner, pending.node))' \
  'lookup_type_path_any?(path, parent_argument_scope(path, owner, pending.node))' \
  -- check_port_fn include_names_port
mutate_compiler_source "a class declared below an include takes the name in its argument" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  'pending.names.each { |path, type| keep_name(path, type, parent_argument_type?(path, pending.owner, pending.node, pending)) }' \
  'nil' \
  -- check_port_fn include_names_port
mutate_compiler_source "the types of a module are there for the arguments of its own include" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    entry.names = names
' \
  '    entry.names = @program.names_here(generic, writer, writer)
' \
  -- check_port_fn include_names_port
mutate_compiler_source "an include written again is the first one whatever its names are by then" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  ' && same_names?(names_in(argument, names), names_in(other, entry.names))' \
  '' \
  -- check_port_fn include_names_port
mutate_compiler_source "an instance included again in other words is another module" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    @pending_generic_includes.each { |pending| drop_repeated_instances(pending.owner.parents) }' \
  '    nil' \
  -- check_port_fn include_names_port
mutate_compiler_source "a class variable has no type declared below it" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  ' || (@program.merge_hook.nil? && @program.names_later_type?(node.declared_type, @current_type))' \
  '' \
  -- check_port_fn include_names_port
mutate_compiler_source "a module's initialiser runs once however many includes lead to it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        times.times { entries << InstanceVarInitializer.new(entry.owner, entry.name, value) }' \
  '        entries << InstanceVarInitializer.new(entry.owner, entry.name, value) if times > 0' \
  -- check_port_fn include_paths_port
mutate_compiler_source "a module's variables stand where its include put them" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '  return table if holders.empty? && (own.nil? || stands_in_order?(table, inherited, own.as(Array(String))))' \
  '  return table' \
  -- check_port_fn include_paths_port
mutate_compiler_source "a superclass holds a class variable ahead of an included module" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'    return self if @class_vars.has_key?(var_name)\n' \
  $'    return self if @class_vars.has_key?(var_name)\n    if self.is_a?(ClassType) && (above = self.as(ClassType).superclass) && (first = inherited_class_var_holder(above, var_name))\n      return first\n    end\n' \
  -- check_port_fn class_var_holder_port
mutate_compiler_source "a copied class variable's first value reads the copy's variables" \
  "$REPO/src/compiler/lower/class_var.iyi" \
  '  declaring = class_var_start(class_var_scope(low)).class_var_holder(cvar.name).as(ModuleType)' \
  '  declaring = cvar_owner(low, cvar.name)' \
  -- check_port_fn class_var_holder_port
mutate_compiler_source "super in a generic module has no self" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  ' || inst.is_a?(GenericModuleInstanceType) || inst.is_a?(GenericModuleType)
' \
  '
' \
  -- check_port_fn generic_module_methods_port
mutate_compiler_source "a class method of a generic module is not called by its bare name" \
  "$REPO/src/compiler/lower/call.iyi" \
  'inst.is_a?(TraitType) || inst.is_a?(GenericClassType) || inst.is_a?(GenericModuleType)' \
  'inst.is_a?(TraitType) || inst.is_a?(GenericClassType)' \
  -- check_port_fn generic_module_methods_port
mutate_compiler_source "a class method of a generic instance has no macro" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  'macro_parent?(self.as(MetaclassType).instance_type)' \
  'self.as(MetaclassType).instance_type.as?(ModuleType)' \
  -- check_port_fn generic_macros_port
mutate_compiler_source "a type parameter inside a written type is unbound to a macro" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '    (written ? written.call : nil) || node' \
  '    node' \
  -- check_port_fn macro_bound_names_port
mutate_compiler_source "a macro merges the classes of a union it is asked for" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return lookup_type_node?(written, scope) unless written.is_a?(Union)' \
  '    return lookup_type_node?(written, scope) unless false && written.is_a?(Union)' \
  -- check_port_fn macro_bound_names_port
mutate_compiler_source "a union as an argument names both classes to a macro" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '    resolved = written_type_node(node, true) || typed(resolved) if node.is_a?(Union)' \
  '    nil' \
  -- check_port_fn macro_bound_names_port
# No proof for written_union's `map(&.devirtualize)`: a macro reads the members through typed_union, which devirtualizes
# them again, so the fixtures and a self-compile answer alike without it.
mutate_compiler_source "a bound union keeps its parentheses among a type arguments" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  'base != "Proc" && !spread && text.starts_with?("(")' \
  'node.is_a?(Union) && !spread && text.starts_with?("(")' \
  -- check_port_fn macro_bound_names_port
mutate_compiler_source "a macro does not know what a generic module includes" \
  "$REPO/src/compiler/semantic/macro_bindings.iyi" \
  'MacroTypeLinks.collect_ancestors(owner, found)' \
  'owner.macro_ancestry.each { |parent| found << parent }' \
  -- check_port_fn macro_bound_names_port
mutate_compiler_source "an alias that names itself is read without end where a def has parameters" \
  "$REPO/src/compiler/syntax/ast.iyi" \
  '    copy.written_type = copy if @written_type' \
  '    nil' \
  -- check_port_fn macro_bound_names_port
mutate_compiler_source "a macro one module imports is the whole program's" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      @program.file_import_macros[loc.filename] = @import_macros if @file_headerless' \
  '      @program.file_import_macros[loc.filename] = @import_macros' \
  -- check_port_fn macro_import_scope_port
mutate_compiler_source "a module does not see the macros its imports brought" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      unless @import_macros.empty?' \
  '      if false' \
  -- check_port_fn macro_import_scope_port
mutate_compiler_source "a macro an import in a class brought is the file's" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    unless @current_type.is_a?(SemanticProgram)
      table = ' \
  '    if false
      table = ' \
  -- check_port_fn macro_import_scope_port
mutate_compiler_source "a def of a module hides the macro an import brought" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    in_body = true if @iyi_unit' \
  '    nil' \
  -- check_port_fn macro_import_scope_port
mutate_compiler_source "an instance of a generic sees the macros an import brought" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'generic_type.as(ModuleType).lookup_call_macro?(node, imports: false)' \
  'generic_type.as(ModuleType).lookup_call_macro?(node)' \
  -- check_port_fn macro_import_scope_port
mutate_compiler_source "a constant of a type parameter name goes before what it is bound to" \
  "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '    known ||= bound_name?(visitor, arg, visitor.child_type(arg))' \
  '    nil' \
  -- check_port_fn constant_and_parameter_port
mutate_compiler_source "what a generic class below extends does not answer for its class object" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'if actual.is_a?(MetaclassType) && (generic = actual.instance_type.generic_base).is_a?(ModuleType)' \
  'if false && actual.is_a?(MetaclassType) && (generic = actual.instance_type.generic_base).is_a?(ModuleType)' \
  -- check_port_fn class_object_hierarchy_port
mutate_compiler_source "super in a class method finds no def of a module the class extends" \
  "$REPO/src/compiler/lower/call.iyi" \
  '(target_owner.is_a?(MetaclassType) || target_owner.is_a?(NonGenericModuleType) || target_owner.is_a?(GenericModuleType))' \
  'target_owner.is_a?(MetaclassType)' \
  -- check_port_fn extended_super_port
mutate_compiler_source "super reads what a class above extends at no arguments" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      super_ancestors(owner, parents, holder)' \
  '      super_ancestors(owner, parents, nil)' \
  -- check_port_fn extended_super_port
mutate_compiler_source "super in a module that extends another has no self" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return !inst.is_a?(SemanticProgram) && !inst.is_a?(FileModule) && !inst.is_a?(LibType) if inst.is_a?(NonGenericModuleType)' \
  '    return false if inst.is_a?(NonGenericModuleType)' \
  -- check_port_fn extended_super_port
mutate_compiler_source "a class method called on one class object of several reads no type parameter" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    TypeQueries.instance_type(owner).devirtualize.as?(GenericInstanceType)' \
  '    (owner.is_a?(VirtualMetaclassType) ? owner : TypeQueries.instance_type(owner)).devirtualize.as?(GenericInstanceType)' \
  -- check_port_fn class_object_hierarchy_port
mutate_compiler_source "@type of a class method called on a hierarchy's class object is the class object" \
  "$REPO/src/compiler/semantic/macro_bindings.iyi" \
  '    owner = TypeQueries.instance_type(scope.as(Type)).devirtualize
    # Hosted `@type`' \
  '    owner = scope.as(Type)
    owner = owner.as(MetaclassType).instance_type if owner.is_a?(MetaclassType)
    owner = owner.devirtualize
    # Hosted `@type`' \
  -- check_port_fn class_object_facts_port
mutate_compiler_source "a macro names a class that has heirs with a plus inside an array of a union" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    name.includes?("+") || holds_generic? ? printed_name : name' \
  '    holds_generic? ? printed_name : name' \
  -- check_port_fn class_object_facts_port
mutate_compiler_source "a tuple of a bare generic class is named without the class's parameters" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    name.includes?("+") || holds_generic? ? printed_name : name' \
  '    name.includes?("+") ? printed_name : name' \
  -- check_port_fn class_object_facts_port
mutate_compiler_source "a generic class's field values are read with the names of the file that makes the instance" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          enter_file_scope(value)
          type_once(value, inner)
          @program.current_imports = saved_imports' \
  '          type_once(value, inner)
          @program.current_imports = saved_imports' \
  -- check_port_fn generic_field_values_port
mutate_compiler_source "a block that only leaves answers nothing its def takes" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'leaves = bt.is_a?(NoReturnType) && !FreeBindings.unbound?(out_node, free_names, bound)' \
  'leaves = false' \
  -- check_port_fn block_leaves_port
mutate_compiler_source "a closure in a block typed ahead of its call keeps the types it had there" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @settle_depth > 0 || @loop_hint_depth > 0 || @blocks_ahead > 0' \
  '    @settle_depth > 0 || @loop_hint_depth > 0' \
  -- check_port_fn block_kept_procs_port
mutate_compiler_source "a block is typed for its answer with the variables its first turn finds" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      break if @refusals.size > refused || passes > saved_vars.size * 4 + 4' '      break' \
  -- check_port_fn block_last_turn_port
mutate_compiler_source "what a next leaves in a variable is not there in the block's next turn" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      if @block_next_states.empty?
        after = @vars[name]?' \
  '      if true
        after = @vars[name]?' \
  -- check_port_fn block_last_turn_port
mutate_compiler_source "a macro goes over no tuple's type" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      unless type.sized' \
  '      unless false' \
  -- check_port_fn macro_tuple_types_port
mutate_compiler_source "a def that expands without end is typed inside itself again" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      if nest > 15 || (nest > 0 && endless.defs.includes?(written_id))' \
  '      if nest > 15' \
  -- check_port_fn endless_blocks_port
mutate_compiler_source "what a field's proc answers is the class an alias names, and none below it" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '          result = remove_alias_if_simple(found)' \
  '          result = found' \
  -- check_port_fn block_alias_output_port
mutate_compiler_source "a recursive alias's class object in a declaration is its union's" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      base = remove_alias_if_simple(lookup_type_node(m.name, current_type))' \
  '      base = lookup_type_node(m.name, current_type)' \
  -- check_port_fn recursive_alias_union_port
mutate_compiler_source "a Float32 literal given to a Float64 parameter is the double nearest its text" \
  "$REPO/src/compiler/lower/helpers.iyi" \
  '      return low.builder.const_float(ir, double_for_single(node.value).to_f32.to_f).as(Value)' \
  '      return low.builder.const_float(ir, node.value.to_f).as(Value)' \
  -- check_port_fn float32_literal_wide_port
mutate_compiler_source "what a ! leaves of a call is printed bare in a ternary" \
  "$REPO/src/compiler/syntax/ast.iyi" \
  '      print_as_expression(@else, sb)' \
  '      @else.to_s(sb)' \
  -- check_port_fn print_expression_port
mutate_compiler_source "a macro does not know the union a parameter is written with" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      return written_union_node(node.types) || evaluate(node)' \
  '      return (node.types.empty? ? written_union_node(node.types) : nil) || evaluate(node)' \
  -- check_port_fn typing_port macro_arguments
# Hosted iyi_unit_file.
mutate_compiler_source "a module stands where a nested one's file was read first" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    header = unit.iyi_unit_place
' \
  '    header : Location? = nil
' \
  -- check_port_fn import_reach_port
mutate_compiler_source "the defs of one derive are not placed against each other" \
  "$REPO/src/compiler/macros/methods.iyi" \
  '      return in_one_text(at, site) if at.macro_expansion' \
  '      return 2 if at.macro_expansion' \
  -- check_port_fn derive_reads_defs_port
# The members of the union a test names are not merged.
mutate_compiler_source "is_a? of a union of classes tests for the class they share" \
  "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '  if visitor.inside_is_a? && !types.empty?' \
  '  if false' \
  -- check_port_fn is_a_union_port
# The same written as a generic.
mutate_compiler_source "is_a? of a Union(B, C) tests for the class they share" \
  "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '  if visitor.inside_is_a? && !args.empty? && base_type.full_name == "Union"' \
  '  if false' \
  -- check_port_fn is_a_union_port
# Hosted NilableCast#update types it Nil.
mutate_compiler_source "x.as?(Int) of a value that is never an Int is an Int or nil" \
  "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '  if filtered.nil? && (bare_generic_trait?(to_type) || !TypeLookup.new(type_node_system(visitor.program).instances).can_be_stored?(to_type))' \
  '  if false' \
  -- check_port_fn is_a_union_port
# Hosted UnionType#virtual_type.
mutate_compiler_source "a class in a union a container holds is only itself, not the classes below it" \
  "$REPO/src/compiler/types/types.iyi" \
  '      if members.any? { |member| virtual_type(member) != member }' \
  '      if false' \
  -- check_port_fn union_member_virtual_port
# The message of a failed cast names the type as written.
mutate_compiler_source "a failed cast to a module names the classes that include it" \
  "$REPO/src/compiler/lower/lower.iyi" \
  '    raise_cast_failed(low, tid, obj_type, TypeQueries.virtual_type(to_raw.as(Type)), node)' \
  '    raise_cast_failed(low, tid, obj_type, to_type, node)' \
  -- check_port_fn cast_failure_port
# `x.as?(T)` in a condition does not narrow x.
mutate_compiler_source "a cast that is truthy narrows the variable it casts" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    @needs_type_filters = 0\n    result = visit_nilable_cast(self, node)' \
  $'    result = visit_nilable_cast(self, node)' \
  -- check_port_fn cast_no_narrow_port
# A module in a union is a receiver whose includers can grow.
mutate_compiler_source "a call on a module in a union keeps the includers its first typing met" \
  "$REPO/src/compiler/types/indirection.iyi" \
  $'    return type.as(UnionType).union_types.any? { |member| includer_dispatch?(member) } if type.is_a?(UnionType)\n' \
  '' \
  -- check_port_fn module_union_late_port
# An expression with no type that the program reaches says so.
mutate_compiler_source "a call the typing found dead traps without a word" \
  "$REPO/src/compiler/lower/call.iyi" \
  '  if raiser = low.analysed.untyped_raise(as_cleaned(low, node), missing_operand(low, node), place || node)' \
  '  if (raiser = low.analysed.untyped_raise(as_cleaned(low, node), missing_operand(low, node), place || node)) && false' \
  -- check_port_fn untyped_reached_port
# What is evaluated before the operand with no type is evaluated.
mutate_compiler_source "a call with an operand that is itself a raise names that operand and runs nothing before it" \
  "$REPO/src/compiler/lower/call.iyi" \
  '  if untyped_operand(low, values).nil? && values.any?' \
  '  if false && values.any?' \
  -- check_port_fn untyped_reached_port
# An argument one alternative takes needs no other: `T | Array(T)`, `Array(T) | T`.
mutate_compiler_source "T | Array(T) given an array takes nothing" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      taken = true if met.type || met.error' \
  $'      return false unless met.type || met.error\n      taken = true' \
  -- check_port_fn union_free_var_port
# The value a break gives reaches the loop.
mutate_compiler_source "a break in a while drops its value" \
  "$REPO/src/compiler/lower/lower.iyi" \
  '    branch_to_phi(low, phi, node.exp, jump_target(node, low.loop_target))' \
  '    branch_to_phi(low, phi, nil, jump_target(node, low.loop_target))' \
  -- check_port_fn while_break_value_port
# The values of the breaks are the type of the loop.
mutate_compiler_source "a while is nil whatever its breaks give" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if types = @while_break_types.delete(node.object_id)' \
  '    if (types = @while_break_types.delete(node.object_id)) && false' \
  -- check_port_fn while_break_value_port
# `self` of a virtual metaclass is its instance.
mutate_compiler_source "self answered by a class method called on any class of a hierarchy is the class" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'        return o.as(VirtualMetaclassType).instance_type if o.is_a?(VirtualMetaclassType)\n' \
  '' \
  -- check_port_fn metaclass_self_port
# The class of a class only the run knows is Class.
mutate_compiler_source "the class of a virtual metaclass has no type" \
  "$REPO/src/compiler/types/unification.iyi" \
  '    if type.is_a?(VirtualMetaclassType) ||' \
  '    if false ||' \
  -- check_port_fn metaclass_self_port
# Named arguments that two overloads of the parent take choose the first that covers them.
mutate_compiler_source "super with named arguments takes no overload" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    if arms.cover_all?\n      if arms.matches.size > 1\n        @super_arms' \
  $'    if arms.cover_all? && node.named_args.nil?\n      if arms.matches.size > 1\n        @super_arms' \
  -- check_port_fn super_named_port
# A narrower tuple is read through the wider one the union holds.
mutate_compiler_source "a tuple the union holds as a wider one is read as if it were laid out so" \
  "$REPO/src/compiler/lower/cast.iyi" \
  $'    held = downcast_from_mixed(low, value, compatible, from_type)\n    return downcast(low, held, to_type, compatible, true)' \
  '    return downcast_from_mixed(low, value, compatible, from_type)' \
  -- check_port_fn union_tuple_cast_port
# A nilable proc in a union carries the id of the proc or of nil.
mutate_compiler_source "a nilable proc is not put in a union" \
  "$REPO/src/compiler/lower/cast.iyi" \
  'value_type.is_a?(NilableType) || value_type.is_a?(NilableProcType) ||' \
  'value_type.is_a?(NilableType) ||' \
  -- check_port_fn union_tuple_cast_port
# A tuple and a proc are values, as hosted declares them.
mutate_compiler_source "a tuple and a proc are a Struct" \
  "$REPO/src/compiler/types/types.iyi" \
  '    return @program.value_type if generic.is_a?(ClassType) && sc == @program.struct_type && generic.superclass == @program.value_type' \
  '    return sc if generic.is_a?(ClassType)' \
  -- check_port_fn restriction_kinds_port
mutate_compiler_source "a union given to a generic is restricted as a whole" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    if arg.is_a?(UnionType) && arg != allowed && written.is_a?(Generic)' \
  '    if arg.is_a?(UnionType) && arg == allowed && written.is_a?(Generic)' \
  -- check_port_fn generic_members_port
mutate_compiler_source "a written proc type takes no union that holds a proc" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    if notation && arg_type.is_a?(UnionType)
      pieces' \
  '    if notation && arg_type.is_a?(UnionType) && node.to_s.empty?
      pieces' \
  -- check_port_fn generic_members_port
mutate_compiler_source "a written proc type is no restriction to compare through an alias" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    first.to_s == second.to_s' \
  '    false' \
  -- check_port_fn typing_port alias_order
mutate_compiler_source "a union written inside a generic is the class its members come from" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    return true if written.type_vars.any?' \
  '    return true if false && written.type_vars.any?' \
  -- check_port_fn typing_port written_restrictions
mutate_compiler_source "an alias of a generic takes only its own instance" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    restricted = ts.restrict(arg, allowed)
    return restricted unless restricted.nil?' \
  '    return ts.restrict(arg, allowed)' \
  -- check_port_fn generic_members_port
mutate_compiler_source "a parameter written _ takes nothing" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    return ArgRestriction.none if node.nil? || node.is_a?(Underscore)' \
  '    return ArgRestriction.none if node.nil?' \
  -- check_port_fn overload_order_port
mutate_compiler_source "a generic written alone goes before an instance of its superclass" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        return false if base.nil? || first_type.is_a?(GenericClassType) || first_type.is_a?(GenericModuleType) || first_type.is_a?(GenericTraitType)
        return false unless first_type.as(Type).subtype_of?(base.as(Type))
        # `Ints`, which includes `Source(Int32)`, is no restriction of `Source(String)`.
        return hosted_restriction_of?(path, second, owner, first_vars, second_vars, RestrictionResolver.new(owner.program))' \
  '        return false if base.nil? || first_type == base
        return first_type.as(Type).subtype_of?(base.as(Type))' \
  -- check_port_fn overload_order_port
mutate_compiler_source "an instance goes before its generic's superclass" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '              return base == other_type' \
  '              return base.subtype_of?(other_type)' \
  -- check_port_fn overload_order_port
mutate_compiler_source "a def replaces one whose named parameters have other names" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'    return false unless required_named(a.args, a.splat_index) == required_named(b.args, b.splat_index)\n    i = 0' \
  '    i = 0' \
  -- check_port_fn overload_order_port
# Each alternative of a written union restricts by itself.
mutate_compiler_source "a named argument restricted by B | C takes any class under the one both come from" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  $'    if written.is_a?(Union)\n      return ArgRestriction.restrict_alternatives(ts, scope, written, arg, owner, bound, free, self_type)\n    end\n' \
  '' \
  -- check_port_fn restriction_kinds_port
# A literal is cast to the alternative of a union it fits.
mutate_compiler_source "a named literal is not cast to an alternative of a union" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '              cast = LiteralCast.of(nodes[named_i], value, allowed.as(Type), written_named)' \
  '              cast = LiteralCast.new(nil)' \
  -- check_port_fn restriction_kinds_port
# A call typed for one def forgets the dispatch an earlier pass gave it.
mutate_compiler_source "a call keeps the dispatch of a loop pass whose types its variable lost" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    # A loop\'s earlier pass can have dispatched the call over types its variable no longer has here.\n    @call_dispatch_targets.delete(node)\n' \
  '' \
  -- check_port_fn loop_redispatch_port
mutate_compiler_source "what the left side of a && tested holds after the right side assigned it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'left_filters = unassigned_filters(cond_type_filters, node.then, then_frame, false, through)' \
  'left_filters = cond_type_filters' \
  -- check_port_fn assigned_tests_port
mutate_compiler_source "what the left side of a || tested holds after the right side assigned it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'left_filters = unassigned_filters(cond_type_filters, node.else, else_frame, true, through_right(node, node.else, else_frame, else_vars))' \
  'left_filters = cond_type_filters' \
  -- check_port_fn assigned_tests_port
mutate_compiler_source "a variable the right side of a && assigned may still hold what it held before" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    gone.each { |name| kept[name] = TypeFilterSpec.new("is_a", after[name]?) }' \
  '' \
  -- check_port_fn assigned_tests_port
mutate_compiler_source "a variable the right side of a && leaves no type is read as of the old one" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'kept[name] = TypeFilterSpec.new("is_a", after[name]?)' \
  'kept[name] = TypeFilterSpec.new("is_a", after[name]?) if after[name]?' \
  -- check_port_fn assigned_tests_port
mutate_compiler_source "a && inside a && joins to its variables those of the way not taken" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      vars = @through_vars\n' \
  '' \
  -- check_port_fn assigned_tests_port
mutate_compiler_source "an assigned value says of its variable what it says of the old one" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    nf.pos[name] = spec' \
  $'    if pf = and_spec(nf.pos[name]?, spec)\n      nf.pos[name] = pf\n    end' \
  -- check_port_fn assigned_tests_port
# A type test typed before a generic instance that passes it is typed again.
mutate_compiler_source "a type test keeps the classes known when it was typed" \
  "$REPO/src/compiler/lower/program.iyi" \
  $'  typed.visitor.check_late_narrowings\n' \
  '' \
  -- check_port_fn late_narrowing_port
# What an earlier pass over the body left is not in the type at the head of the loop.
mutate_compiler_source "a loop keeps every type an earlier pass over its body left" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'            base = pass <= SHRINKING_PASSES ? before_cond_vars_copy[name]? || start_t : start_t\n' \
  $'            base = start_t\n' \
  -- check_port_fn loop_shrinking_port
# Nor is it in a block's.
mutate_compiler_source "a block keeps every type an earlier pass over it left" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'passes < SHRINKING_PASSES ? before : entry' \
  'entry' \
  -- check_port_fn loop_shrinking_port
# The `break`s of a pass that is typed again leave the call with nothing.
mutate_compiler_source "a block typed again keeps the flows its breaks left before" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      truncate_exits(exits_mark, breaks_mark)\n' \
  '' \
  -- check_port_fn loop_shrinking_port
# A node the last pass finds unreachable loses the type an earlier one gave it.
mutate_compiler_source "a node with no type keeps the one an earlier pass over the loop gave it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    # A loop\'s earlier pass can have given it a type.\n    @node_types.delete(node)\n' \
  '' \
  -- check_port_fn loop_redispatch_port
# A value held in memory is copied to the class variable, not the address it is at.
mutate_compiler_source "a wide class variable's first value is stored as its address" \
  "$REPO/src/compiler/lower/class_var.iyi" \
  $'      value_type = low.analysed.type_of?(node).as(Type)\n      assign(low, global, cvar.type, value_type, val)\n    elsif ir.int?' \
  $'      value_type = low.analysed.type_of?(node).as(Type)\n      store_aligned(low, val, global)\n    elsif ir.int?' \
  -- check_port_fn class_var_wide_port
# A loop typed again takes back what its last pass returned, and a block it does not type again returns it again.
mutate_compiler_source "a block a loop does not type again returns nothing" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          block_flow.returned = start.returned if old_return_types' \
  '' \
  -- check_port_fn typing_port yield_answers
# A proc literal's type stands while the locals it names have the types it was typed with.
mutate_compiler_source "a proc literal in a yielded block keeps the types of the block's first typing" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      if closure_typing_holds?(made)' \
  '      if true' \
  -- check_port_fn block_closures_port
# A block is typed again as a settling list is.
mutate_compiler_source "a closure in a yielded block is typed again only where a statement list settles" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @settle_depth > 0 || @loop_hint_depth > 0' \
  '    @settle_depth > 0' \
  -- check_port_fn block_closures_port
# A pass thrown away takes a closure's refusals along.
mutate_compiler_source "a closure refused in a pass thrown away is taken as it was" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    return false if made.refused\n' \
  '' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_closure_refused_again.iyi" --prelude
# A pass thrown away leaves its refusal behind: the next one may type the block.
mutate_compiler_source "an untyped block in unreachable code is refused in the last pass only" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      if @dead_depth > 0 || leaf_call_below?(blk.body)\n        refuse_untyped_block(anchor)' \
  $'      if @dead_depth > 0 && @speculation.depth == 0\n        refuse_untyped_block(anchor)' \
  -- check_port_fn dead_block_closured_port
# A closure in a closure.
mutate_compiler_source "a proc literal in a proc literal keeps the types of its first typing" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    inner.loop_hint_depth = @loop_hint_depth\n' \
  '' \
  -- check_port_fn block_closures_port
# A branch that is a lone `if` ends as that `if` does, and one of several statements as its list does.
mutate_compiler_source "an if whose branch ends in dead code goes on" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    ended = dead || ended_dead?(branch)' \
  '    ended = dead || (negative && ended_dead?(branch))' \
  -- check_port_fn dead_ends_port
# The else branch too (`unless`).
mutate_compiler_source "an unless whose body ends in dead code goes on" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    ended = dead || ended_dead?(branch)' \
  '    ended = dead || (!negative && ended_dead?(branch))' \
  -- check_port_fn dead_ends_port
# What the list says.
mutate_compiler_source "a branch of several statements never ends in dead code" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      @list_ended_dead = dead_here || @flow_dead' \
  '      @list_ended_dead = false' \
  -- check_port_fn dead_ends_port
# The flow of a def's body is its own.
mutate_compiler_source "a call whose body ends its flow ends the caller's" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    @flow_dead = old_flow_dead\n    @with_scope = old_with_scope' \
  $'    @with_scope = old_with_scope' \
  -- check_port_fn dead_end_call_port
# A block ends itself, not the def that yields to it.
mutate_compiler_source "a block that ends its flow ends the code after the yield" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    @flow_dead = old_flow_dead\n    @current_in_new = old_in_new' \
  $'    @current_in_new = old_in_new' \
  -- check_port_fn dead_end_block_port
# Hosted's visitor of a block has no loop.
mutate_compiler_source "a block written in a loop is in that loop" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  $'if node.unpacks\n    node.body.accept(ClosureWalk.new(@facts, @visitor, frame, false, true))' \
  $'if node.unpacks\n    node.body.accept(ClosureWalk.new(@facts, @visitor, frame, @h_while, true))' \
  -- check_port_fn loop_captures_port
mutate_compiler_source "the lowering asks the root typer about a call a closure's body typed without converting" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @unconverted_calls = outer ? outer.unconverted_calls : Set(UInt64).new' \
  '    @unconverted_calls = Set(UInt64).new' \
  -- check_port_fn own_faults_port
mutate_compiler_source "a cast in a list typed in passes waits for the last one" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    closured = @settle_depth > 0 || !@literal_def.nil? && node.obj.is_a?(Var)' \
  '    closured = !@literal_def.nil? && node.obj.is_a?(Var)' \
  -- check_port_fn own_faults_port
mutate_compiler_source "a pass typed again has declared nothing of the one before" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          set_aside_declarations(pass.names_mark)' \
  '          nil' \
  -- check_port_fn own_faults_port
mutate_compiler_source "macro code of an included generic module's def names the module's parameter" \
  "$REPO/src/compiler/semantic/share.iyi" \
  '            scanner = MutationScanner.new(type, module_owner, definition, @visitor.expansions, bound)' \
  '            scanner = MutationScanner.new(type, module_owner, definition, @visitor.expansions, Hash(String, Type).new)' \
  -- check_port_fn own_faults_port
mutate_compiler_source "a cleanup typed as its proc declares again what its copy in place did" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return existing.node.object_id != node.object_id && !cleanup_copy?(existing.node, node)' \
  '      return existing.node.object_id != node.object_id' \
  -- check_port_fn own_faults_port
mutate_compiler_source "a call through a module is looked up again over what its last typing had" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '            site = last' \
  '            nil' \
  -- check_port_fn own_faults_port
mutate_compiler_source "a closure reads what its variable held when it was made" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '        record_late(binding, reads, writes, program) if home.node.node_id == @node.node_id' \
  '        nil' \
  -- check_port_fn late_closure_reads_port
mutate_compiler_source "what a loop assigns above a closure in it does not come after the closure" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '    @closed || @order > made.order || repeats_with?(made, depth)' \
  '    @closed || @order > made.order' \
  -- check_port_fn late_closure_reads_port
mutate_compiler_source "a block that is gone when its call returns reads what is assigned after it" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '    return @closed if made.passing' \
  '' \
  -- check_port_fn passing_blocks_port
mutate_compiler_source "a program's own def is held not to keep its block" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '!place.nil? && in_library?(place.filename) && GivenBlock' \
  '!place.nil? && GivenBlock' \
  -- check_port_fn passing_blocks_port
mutate_compiler_source "a block the standard library keeps is held to be gone" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  ' && GivenBlock.passes?(@visitor, target)' \
  '' \
  -- check_port_fn passing_blocks_port
mutate_compiler_source "a block a list keeps is held to be gone" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '    @kept = true if it?(node) || node.is_a?(Primitive)' \
  '    @kept = true if it?(node)' \
  -- check_port_fn passing_blocks_port
mutate_compiler_source "what a macro writes in a block is lost to the defer around it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    # What a macro wrote.\n    if node.is_a?(Call) && (expanded = node.as(Call).expanded)\n' \
  $'    # What a macro wrote.\n    if node.is_a?(Call) && (expanded = node.as(Call).expanded) && false\n' \
  -- check_port_fn macro_block_writes_port
mutate_compiler_source "the locals of a constant's value are the program's" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  $'    return false if walk_initializer?(node.target, node.value)\n    node.value.accept(self)\n' \
  $'    node.value.accept(self)\n' \
  -- check_port_fn initializer_names_port
mutate_compiler_source "the locals of the value a class or an instance variable begins with are the program's" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  $'      return !walk_initializer?(var_node, initial)\n' \
  $'      return true\n' \
  -- check_port_fn initializer_names_port
mutate_compiler_source "a local a typeof sets is the program's" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  $'    elsif @in_typeof\n' \
  $'    elsif @in_typeof && false\n' \
  -- check_port_fn initializer_names_port
mutate_compiler_source "a next or a break leaves the scope of a defer without its cleanup" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'          leave_through_cleanup(states[i], writes, after_cleanup, swap)\n' \
  '' \
  -- check_port_fn defer_jumps_port
mutate_compiler_source "a break out of a block leaves the scope of a defer without its cleanup" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    if exits = @jump_block_exits\n      lists << exits\n    end\n' \
  '' \
  -- check_port_fn defer_jumps_port
mutate_compiler_source "a next out of a block leaves the scope of a defer without its cleanup" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    lists = [@block_next_states]\n' \
  $'    lists = [[] of LocalTable]\n' \
  -- check_port_fn defer_jumps_port
mutate_compiler_source "a break out of a loop leaves the scope of a defer without its cleanup" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    lists << @while_break_vars.last unless @while_break_vars.empty?\n' \
  '' \
  -- check_port_fn defer_jumps_port
mutate_compiler_source "a next out of a loop leaves the scope of a defer without its cleanup" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    lists << @while_next_vars.last unless @while_next_vars.empty?\n' \
  '' \
  -- check_port_fn defer_jumps_port
mutate_compiler_source "what a block of the cleanup wrote is lost where a next leaves" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      state[name] = @program.type_merge(state[name]? || @program.nil_type, type)\n' \
  '' \
  -- check_port_fn defer_jumps_port
mutate_compiler_source "a turn of a while forgets what the one before left in a local first bound in it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          if kept_for_next_turn?(node, name, end_t, turns_mark, break_vars_list)' \
  '          if false' \
  -- check_port_fn kept_turns_port
mutate_compiler_source "a break takes along what its own turn set and no more" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return keep_turns(loop, name) if type && type.nilable?' \
  '      return keep_turns(loop, name) if false && type && type.nilable?' \
  -- check_port_fn kept_turns_port
mutate_compiler_source "what a next leaves in a local first bound in a while is forgotten" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return body_end if next_states.empty?' \
  '    return body_end' \
  -- check_port_fn kept_turns_port
mutate_compiler_source "a loop typed again asks again what its turns keep" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if (kept = @kept_turns[loop]?) && kept.includes?(name)' \
  '    if false' \
  -- check_port_fn kept_turns_port
mutate_compiler_source "a break leaves a loop without what the last turn left" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'if !all_have && !before_cond_vars.has_key?(name) && ' \
  'if false && ' \
  -- check_port_fn kept_turns_port
mutate_compiler_source "a local no turn gets to has no type behind the loop" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    unset.each do |name|' \
  '    ([] of String).each do |name|' \
  -- check_port_fn kept_turns_port
mutate_compiler_source "a block's own local is the one the last turn left" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      block_context = @vars.written' \
  '      block_context = @vars.dup' \
  -- check_port_fn kept_turns_port
mutate_compiler_source "a kept block's own local is the one the last turn left" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                @vars = @vars.written' \
  '                @vars = @vars.dup' \
  -- check_port_fn kept_turns_port
mutate_compiler_source "a local a turn has written stays the last turn's" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @vars.wrote(name)' \
  '' \
  -- check_port_fn kept_turns_port
mutate_compiler_source "what an inner loop writes stays the last turn's behind it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    after_while.release(body_vars)' \
  '' \
  -- check_port_fn kept_turns_port
mutate_compiler_source "what a branch writes stays the last turn's in the other" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      @vars.release(before.vars)' \
  '' \
  -- check_port_fn kept_turns_port
mutate_compiler_source "a copy of the locals forgets what is the last turn's alone" \
  "$REPO/src/compiler/semantic/local_table.iyi" \
  'LocalTable.new(@names, @types, @bits, @marks, @places, @near, @unset, @kept)' \
  'LocalTable.new(@names, @types, @bits, @marks, @places, @near, @unset, nil)' \
  -- check_port_fn kept_turns_port
mutate_compiler_source "a closure's read of a late nil is told as any" \
  "$REPO/src/compiler/semantic/error_report.iyi" \
  '    return "#{lead}#{late_sentence(late)}" if late' \
  '' \
  -- check_port_fn late_closure_reads_port
mutate_compiler_source "a table takes the place a name was guessed at without a look" \
  "$REPO/src/compiler/semantic/local_table.iyi" \
  ' && @names[guess].object_id == name.object_id # near-is-a-guess' \
  '' \
  -- check_port_fn branch_names_port
mutate_compiler_source "a table that knows its names is not told of the next one" \
  "$REPO/src/compiler/semantic/local_table.iyi" \
  $'    if near = @near\n      near.add(name)' \
  $'    if near = @near\n      nil' \
  -- check_port_fn branch_names_port
mutate_compiler_source "a branch does not know the names the one before it set" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      @vars.note_unset(before.vars)' \
  '' \
  -- check_port_fn branch_names_port
mutate_compiler_source "a block behind a branch that returns does not know its names" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    merged_vars.note_unset(else_vars)' \
  '' \
  -- check_port_fn branch_names_port
mutate_compiler_source "a block behind an else branch of an unless that returns does not know its names" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    merged_vars.note_unset(then_vars)' \
  '' \
  -- check_port_fn branch_names_port
mutate_compiler_source "a block behind a loop does not know the names a turn set" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    after_while.note_unset(body_vars)' \
  '' \
  -- check_port_fn branch_names_port
mutate_compiler_source "a loop typed again forgets the names before it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      next_vars.unset = before_cond_vars_copy.unset' \
  '' \
  -- check_port_fn branch_names_port
mutate_compiler_source "a block in a later branch has a local of its own" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      hold_unset(block.body, block)' \
  '' \
  -- check_port_fn branch_names_port
mutate_compiler_source "a proc in a later branch has a local of its own" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    hold_unset(node.def.body, nil) unless @vars.unset.nil?' \
  '' \
  -- check_port_fn branch_names_port
mutate_compiler_source "a macro in a block writes no name of an earlier branch" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @macros = true if node.is_a?(Call) && @visitor.names_macro?(node)' \
  '' \
  -- check_port_fn branch_names_port
mutate_compiler_source "a block that reads a name writes it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      next unless writes.macros || writes.written?(name) || writes.declared.includes?(name)' \
  '' \
  -- check_port_fn branch_names_port
mutate_compiler_source "the branches of an unless are typed in no order of the text" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if node.else_first && text_order_told?(node)' \
  '    if false' \
  -- check_port_fn branch_names_port
mutate_compiler_source "a macro's block in an unless says nothing of the order" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @names.visit_any(node) if node.is_a?(Call)' \
  '' \
  -- check_port_fn branch_names_port
mutate_compiler_source "a proc's walk takes the branches of an unless as the if has them" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '    return true unless @visitor.else_first.has_key?(node)' \
  '    return true' \
  -- check_port_fn branch_names_port
mutate_compiler_source "a closured local a scope read finds unset has no room for nil" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '!binding.variable.type.nilable? && binding.read_nil' \
  'false && binding.read_nil' \
  -- mutation_with_line "$REPO/src/compiler/semantic/closures.iyi" \
  '          if held.size > binding.assigned_types.size' '          if false' \
  check_port_fn typing_port unset_branches
mutate_compiler_source "a local an out defines takes any value" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    declare_local(name, out_node, pointee, pointee, exp)' \
  '' \
  -- check_port_fn out_locals_port
mutate_compiler_source "an out defines a name an earlier branch has" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if @vars.written?(name) || (unset && unset.includes?(name))' \
  '    if @vars.written?(name)' \
  -- check_port_fn out_locals_port
mutate_compiler_source "a proc that writes an out local has one of its own" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '    bind_local(exp, type, type, true)' \
  '    nil' \
  -- check_port_fn out_locals_port
mutate_compiler_source "what a block read in a pass thrown away says its variable has widened" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      ClosuredHints.active.truncate_log(reads_mark)\n      truncate_exits(' \
  '      truncate_exits(' \
  -- check_port_fn typing_port closured_passes
mutate_compiler_source "what a loop read in a pass thrown away says its variable has widened" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      ClosuredHints.active.truncate_log(reads_mark)\n      discard_loop_pass(' \
  '      discard_loop_pass(' \
  -- check_port_fn typing_port closured_passes
mutate_compiler_source "a literal called where it is written is kept" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '    elsif (called = call.obj).is_a?(ProcLiteral) && call.name == "call"' \
  '    elsif (called = call.obj).is_a?(ProcLiteral) && false' \
  -- check_port_fn passing_blocks_port
mutate_compiler_source "any method of a literal calls it" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '(called = call.obj).is_a?(ProcLiteral) && call.name == "call"' \
  '(called = call.obj).is_a?(ProcLiteral)' \
  -- check_port_fn passing_blocks_port
mutate_compiler_source "a name a block takes a tuple apart into is the scope's for a defer" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      type = @blocks.any? { |block| block.declares?(name) } ? nil : @visitor.type_of?(target)' \
  '      type = @visitor.type_of?(target)' \
  -- check_port_fn typing_port cleanup_names
mutate_compiler_source "a block inside another has no names of its own for a defer" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      @blocks << node\n' \
  $'      @blocks << @blocks[0]\n' \
  -- check_port_fn typing_port cleanup_names
mutate_compiler_source "what a turn leaves in a local of the condition is lost behind the loop" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    keep_condition_locals(node.cond, before_cond_vars_copy, before_cond_untyped, after_cond_vars, body_vars, next_states) unless endless_while\n' \
  '' \
  -- check_port_fn typing_port condition_locals
mutate_compiler_source "what a next leaves in a local of the condition is lost behind the loop" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      next_states.each do |state|\n        if ended = state[name]?' \
  $'      ([] of LocalTable).each do |state|\n        if ended = state[name]?' \
  -- check_port_fn typing_port condition_locals
mutate_compiler_source "a local every way of the condition sets holds what the turn left" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      next if writes.names.includes?(name)\n' \
  '' \
  -- check_port_fn typing_port condition_locals
mutate_compiler_source "one both branches of the condition set is set by neither" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      in_both(node.then, node.else)\n' \
  '' \
  -- check_port_fn typing_port condition_locals
# Nor has that of a proc literal.
mutate_compiler_source "a proc literal written in a loop is in that loop" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '    proc_def.body.accept(ClosureWalk.new(@facts, @visitor, frame))' \
  '    proc_def.body.accept(ClosureWalk.new(@facts, @visitor, frame, @h_while))' \
  -- check_port_fn loop_captures_port
mutate_compiler_source "a defer a macro writes is lowered over its expansion alone" \
  "$REPO/src/compiler/semantic/normalizer.iyi" \
  '    exps = apply_defers(exps) unless expansion_top?(node)' \
  '    exps = apply_defers(exps)' \
  -- check_port_fn macro_defer_port
mutate_compiler_source "a macro's expansion that writes a defer does not take the rest of the list" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      tree.expressions.concat(take_rest(list, index))' \
  '      take_rest(list, index)' \
  -- check_port_fn macro_defer_port
mutate_compiler_source "a defer of a macro a macro calls covers the outer expansion alone" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      pull_rest(list)\n      tree.expressions' \
  '      tree.expressions' \
  -- check_port_fn macro_defer_port
mutate_compiler_source "a defer of an inline site in an expansion covers that expansion alone" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      pull_rest(node)\n      node.expressions =' \
  '      node.expressions =' \
  -- check_port_fn macro_defer_port
mutate_compiler_source "a macro in an enum writes code" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '@program.macro_path_lookup(holder), body: body)' \
  '@program.macro_path_lookup(holder))' \
  -- check_port_fn enum_macro_members_port
mutate_compiler_source "a class method of an extended generic module reads no parameter" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    holder.is_a?(GenericInstanceType) ? TypeQueries.replace_type_parameters(extended, holder.type_vars) : extended' \
  '    extended' \
  -- check_port_fn extend_generic_port
mutate_compiler_source "a module the program extends gives it no functions" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    include_once(@current_type.is_a?(SemanticProgram) ? @current_type : @current_type.metaclass, type' \
  '    include_once(@current_type.metaclass, type' \
  -- check_port_fn extend_generic_port
mutate_compiler_source "a supertrait's parameter stays the trait's own" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'      answer || arg\n' \
  $'      arg\n' \
  -- check_port_fn generic_supertraits_port
mutate_compiler_source "a C struct's fields follow the ones it includes" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'        include_c_struct(type, field.as(Include))\n        next' \
  '        next' \
  -- check_port_fn c_struct_bodies_port
mutate_compiler_source "an alias of a trait is no trait" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    trait_type = @program.remove_alias(@program.lookup_type_node(node.trait, @current_type))' \
  '    trait_type = @program.lookup_type_node(node.trait, @current_type)' \
  -- check_port_fn alias_reopened_port
mutate_compiler_source "a macro's argument written {{ }} is handed over unread" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '    elsif node.is_a?(MacroExpression) && node.output' \
  '    elsif false && node.is_a?(MacroExpression) && node.output' \
  -- check_port_fn macro_type_facts_port
mutate_compiler_source "a constant's written type is not read" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'        inner.check_const_type(c)\n' \
  '' \
  -- check_port_fn typed_constants_port
mutate_compiler_source "a def's forall is not written" \
  "$REPO/src/compiler/syntax/ast.iyi" \
  $'      sb << " forall " << fv.join(", ")\n' \
  $'      nil\n' \
  -- check_port_fn macro_rewritten_port
mutate_compiler_source "a {% unless %} is written as an if" \
  "$REPO/src/compiler/syntax/ast.iyi" \
  '      sb << (current.is_unless ? "{% unless "' \
  '      sb << (false ? "{% unless "' \
  -- check_port_fn macro_rewritten_port
mutate_compiler_source "an argument a macro does not write is taken for a typed one" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return false unless (answered = type_of?(node)) && answered.nil_type?' \
  '    return false unless (answered = child_type(node)) && answered.nil_type?' \
  -- check_port_fn macro_argument_dropped_port
mutate_compiler_source "a def of a generic module reads the parameters of its receiver" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    MacroBindings.of(defining_body_instance(@scope) || @scope, free, written)' \
  '    MacroBindings.of(@scope, free, written)' \
  -- check_port_fn macro_parameters_port
mutate_compiler_source "a macro called in a generic type knows no parameters" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'inside_type: call_in_type, bindings: bindings)' \
  'inside_type: call_in_type)' \
  -- check_port_fn macro_parameters_port
mutate_compiler_source "the body of a class or module that is one inline macro site loses its expansion" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    Expressions.new([body] of ASTNode)' \
  '    body' \
  -- check_port_fn hooked_macro_bodies_port
mutate_compiler_source "a body that is one macro site loses what a hook writes" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    entry.body = lone_site ? Expressions.new(before + body.as(Expressions).expressions + after) : wrapped' \
  '    entry.body = wrapped' \
  -- check_port_fn hooked_macro_bodies_port
mutate_compiler_source "a kind of node above a node's own class has no nodes" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '    when "BinaryOp"        then class_of?("BinaryOp And Or", class_name)' \
  '    when "BinaryOp"        then false' \
  -- check_port_fn macro_type_layout_port
mutate_compiler_source "a union in macro code is laid out without its tag" \
  "$REPO/src/compiler/macros/type_facts.iyi" \
  '    MacroLayout.new(align + padded(size, align), align)' \
  '    MacroLayout.new(padded(size, align), align)' \
  -- check_port_fn macro_type_layout_port
mutate_compiler_source "a macro's named argument is matched to a parameter's own name" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '        a_macro.args.each { |ma| name = ma.name if ma.external_name == named_arg.name }' \
  '        a_macro.args.each { |ma| name = ma.name if ma.name == named_arg.name }' \
  -- check_port_fn macro_external_names_port
mutate_compiler_source "an annotation before an impl stays for the first method in it" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'  def visit(node : ImplDef) : Bool\n    annotations = take_annotations' \
  $'  def visit(node : ImplDef) : Bool\n    annotations = [] of Annotation' \
  -- check_port_fn impl_annotations_port
mutate_compiler_source "a case in an arm reads the outer case's subject as its own" \
  "$REPO/src/compiler/semantic/literal_expander.iyi" \
  '    return super if cond.nil? || cond.is_a?(TupleLiteral)' \
  '    return super' \
  -- check_port_fn case_it_port
mutate_compiler_source "a block's own parameter named it is the subject" \
  "$REPO/src/compiler/semantic/literal_expander.iyi" \
  '    node.args.each { |arg| arg.transform(self) }' \
  '    nil' \
  -- check_port_fn case_it_port
mutate_compiler_source "a proc's own parameter named it is the subject" \
  "$REPO/src/compiler/semantic/literal_expander.iyi" \
  $'    return node if node.args.any? { |arg| arg.name == "it" }\n    super' \
  '    super' \
  -- check_port_fn case_it_port
# The match's own binding, in the call and in each arm of a dispatch.
mutate_compiler_source "an overload that takes some members of a union binds its free variable again from those" \
  "$REPO/src/compiler/semantic/match.iyi" \
  $'    made.kept_bound = bound if narrowed\n' \
  '' \
  -- check_port_fn union_members_free_port
# Each arm of a call on a union of pointers is the primitive of its own pointer.
mutate_compiler_source "a pointer in a union of them has no primitives" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '  if name.starts_with?("pointer_")
' \
  '  if name.starts_with?("pointer_") && false
' \
  -- check_port_fn pointer_union_port
# The value written through a pointer is widened to what the pointer holds.
mutate_compiler_source "value= on a pointer stores a value of the argument's type" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '    assign(low, values[0], target, actual, values[1])' \
  '    assign(low, values[0], target, target, values[1])' \
  -- check_port_fn pointer_union_port
# An aggregate given to `value=` stays the address it is at.
mutate_compiler_source "value= on a union of pointers takes an aggregate loaded" \
  "$REPO/src/compiler/lower/call.iyi" \
  ' && primitive_name(arm.definition.body) != "pointer_set"' \
  '' \
  -- check_port_fn pointer_union_port
# `pointerof(@@x)` reads the variable: the declaration's call or the flag sets its first value.
mutate_compiler_source "every pointer to a class variable makes its first value again" \
  "$REPO/src/compiler/lower/class_var.iyi" \
  '  low.last = class_var_pointer(low, class_var_of(low, node))' \
  $'  initialize_class_var(low, class_var_of(low, node))\n  low.last = class_var_pointer(low, class_var_of(low, node))' \
  -- check_port_fn class_var_pointer_port
mutate_compiler_source "no constant asks whether its first value is made" \
  "$REPO/src/compiler/semantic/constant_cycles.iyi" \
  '        constant.needs_itself = true' \
  '        constant.needs_itself = false' \
  -- check_port_fn constant_cycle_port
mutate_compiler_source "a constant that reads itself alone is no cycle" \
  "$REPO/src/compiler/semantic/constant_cycles.iyi" \
  '    return if members.size == 1 && !step.reached.includes?(step.node)' \
  '    return if members.size < 3' \
  -- check_port_fn constant_cycle_port
mutate_compiler_source "a task the maker waits for waits for the maker" \
  "$REPO/src/iyi/concurrency.iyi" \
  '      aside = holds_up?(fiber, first) if !aside && first != 0_u64' \
  '      aside = false' \
  -- check_port_fn constant_cycle_port
mutate_compiler_source "every task of a group the holder has open goes without the turn" \
  "$REPO/src/iyi/concurrency.iyi" \
  '(opened.is_a?(Nil) || begun_before?(fiber, step[3], opened))' \
  'true' \
  -- check_port_fn constant_cycle_port
mutate_compiler_source "a value another fiber is making needs itself" \
  "$REPO/src/iyi/concurrency.iyi" \
  'needed = !gone && holds_up?(current, flag.address)' \
  'needed = !gone' \
  -- check_port_fn constant_cycle_port
mutate_compiler_source "a wait never gives up its thread" \
  "$REPO/src/iyi/concurrency.iyi" \
  '      if looks < SPINS || other == 0_u64 ||' \
  '      if true ||' \
  -- check_port_fn constant_cycle_port
mutate_compiler_source "the turn stays with an initializer that panicked" \
  "$REPO/src/iyi/concurrency.iyi" \
  '      give_up(me)' \
  '      me' \
  -- check_port_fn constant_cycle_port
mutate_compiler_source "a thread-local class variable starts on the first thread alone" \
  "$REPO/src/compiler/lower/class_var.iyi" \
  '  if st.read || each_thread_initializes?(low, cvar)' \
  '  if st.read' \
  -- check_port_fn thread_local_start_port
# A field of a C struct held by another C struct is set where the outer one lives.
mutate_compiler_source "a field of a nested C struct is set in a loaded value, not where the struct lives" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '  elsif name == "struct_or_union_set"' \
  '  elsif name == "struct_or_union_set" && false' \
  -- check_port_fn c_struct_nested_port
# `offsetof(T, @x)` and `typeof(@x)` in a proc literal read no self.
mutate_compiler_source "offsetof in a proc literal reads the instance variable it names" \
  "$REPO/src/compiler/lower/proc.iyi" \
  '    return false if node.is_a?(OffsetOf) || node.is_a?(TypeOf)' \
  '    return false if node.is_a?(TypeOf)' \
  -- check_port_fn proc_offsetof_port
# An instance variable written with its own generic class, which has subclasses, is typed for each instance.
mutate_compiler_source "a virtual type keeps the type parameters of its base when an instance is made" \
  "$REPO/src/compiler/types/types.iyi" \
  '      return type if replaced.object_id == base.object_id
      return virtual_type(replaced)' \
  '      return type' \
  -- check_port_fn generic_self_ref_port
# A block that ends in nil and is left by a `next` with an object yields the null reference.
mutate_compiler_source "the nil a block ends in is not made the reference its next gives" \
  "$REPO/src/compiler/lower/block.iyi" \
  '      elsif body_type && !join_t.is_a?(NilType) && !join_t.is_a?(VoidType)' \
  '      elsif body_type && join_t.is_a?(NilType)' \
  -- check_port_fn block_nil_value_port
# A class variable written with a class that has subclasses holds any of them.
mutate_compiler_source "a declared class variable has the written class, not its virtual type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          held = TypeQueries.virtual_type(decl_type)
          declared_var =' \
  '          held = decl_type
          declared_var =' \
  -- check_port_fn class_var_base_port
# A def of a base class run on any of its subclasses reads the class variable copy of the class it runs on.
mutate_compiler_source "a class variable read on a subclass is the base class's own copy" \
  "$REPO/src/compiler/lower/class_var.iyi" \
  '    copy = owner.as(ModuleType).lookup_class_var?(cvar.name)' \
  '    owner = base
    copy = owner.as(ModuleType).lookup_class_var?(cvar.name)' \
  -- check_port_fn class_var_virtual_port
mutate_compiler_source "the defs after one whose typing raised are not typed" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      from = collect.number + 1' \
  '      from = count' \
  -- check_port_fn probe_raise_port
mutate_compiler_source "an instance whose typing raised is typed again by the next def that calls it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        collect.fail(key, @refusals[frame.refusal_mark])' \
  '        @def_instances.delete(key)' \
  -- check_port_fn probe_raise_port
# What a refused program costs (LateInstances): a refusal no call on a generic class can have caused is not put off, and the
# run that put one off finds the instances itself.
mutate_compiler_source "every refusal after a call on a generic class is put off" \
  "$REPO/src/compiler/semantic/late_instances.iyi" \
  '    @@root_mark = @@notes' \
  '    @@root_mark = 0' \
  -- check_port_fn refusal_typed_once_port
mutate_compiler_source "every refusal in the code after such a call is put off, whatever it stands on" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    LateInstances.defer? && (refusal.late || !LateInstances.deferred.nil?)' \
  '    LateInstances.defer?' \
  -- check_port_fn refusal_typed_apart_port missing
mutate_compiler_source "a method that is not there waits for its arguments" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return @late_receiver > @late_mark if reason.starts_with?' \
  '      return LateInstances.flow > @late_mark if reason.starts_with?' \
  -- check_port_fn refusal_typed_apart_port missing
mutate_compiler_source "an argument that does not fit is refused whatever it is" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        return @late_receiver > @late_mark || 1 <= @late_argument <= number' \
  '        return @late_receiver > @late_mark' \
  -- check_port_fn late_grown_port typed
mutate_compiler_source "an argument that does not fit waits for those after it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        return @late_receiver > @late_mark || 1 <= @late_argument <= number' \
  '        return @late_receiver > @late_mark || 1 <= @late_argument' \
  -- check_port_fn refusal_typed_apart_port typed
mutate_compiler_source "a call no def fits is refused whatever its arguments are" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    end
    LateInstances.flow > @late_mark
' \
  '    end
    false
' \
  -- check_port_fn late_grown_port several
mutate_compiler_source "a refused call does not look at the calls around it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @late_around = late_here?' \
  '    @late_around = false' \
  -- check_port_fn late_grown_port around
mutate_compiler_source "what a call types after its arguments does not stand on them" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @late_args = false
    @late_taken' \
  '    @late_taken' \
  -- check_port_fn late_grown_port handed
mutate_compiler_source "an argument waits for the others of its call" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @late_around || (!@late_args && @late_mark >= 0' \
  '    @late_around || (@late_mark >= 0' \
  -- check_port_fn refusal_typed_apart_port beside
mutate_compiler_source "a local forgets where its value came from" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    LateInstances.read_late if !@late_locals.empty? && @late_locals.includes?(node.name)
' \
  '' \
  -- check_port_fn late_grown_port captured
mutate_compiler_source "a block's parameters stand on nothing" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '@late_locals.add(arg.name) if tuple_name || !block_input_named?(target_def, index) }' \
  '@late_locals.add(arg.name) if tuple_name }' \
  -- check_port_fn late_grown_port captured
mutate_compiler_source "a block's parameter written as a free variable is taken for its type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return false if input.names.size == 1 && free && free.includes?(input.names[0])
' \
  '' \
  -- check_port_fn late_grown_port captured
mutate_compiler_source "a block's parameter is not compared with the other defs of the name" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return false unless (written ||= input.to_s) == input.to_s
' \
  '      written ||= input.to_s
' \
  -- check_port_fn late_grown_port overload
mutate_compiler_source "a block that is kept waits for its call's arguments" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                  @late_mark = -1
' \
  '' \
  -- check_port_fn refusal_typed_apart_port block
mutate_compiler_source "an object made waits for what it was given" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '(LateInstances.flow > flow && !made_by_name?(node.value))' \
  'LateInstances.flow > flow' \
  -- check_port_fn refusal_typed_apart_port made
mutate_compiler_source "a def that says what it returns is not taken at its word" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    LateInstances.forget(@late_mark) if ' \
  '    LateInstances.forget(@late_mark) if false && ' \
  -- check_port_fn refusal_typed_apart_port answered
mutate_compiler_source "the program's own statements wait whatever they stand on" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '  @late_around : Bool = false
' \
  '  @late_around : Bool = true
' \
  -- check_port_fn refusal_typed_apart_port missing
mutate_compiler_source "an instance typed with a call on a generic class does not say so" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        LateInstances.take_noted if latest.late_noted' \
  '        LateInstances.take_noted if false && latest.late_noted' \
  -- check_port_fn late_taken_port
mutate_compiler_source "a program that typed is typed again for what its spawns may not take" \
  "$REPO/src/compiler/compiler.iyi" \
  '      break if @typed_through' \
  '      nil' \
  -- check_port_fn refusal_spawn_port
mutate_compiler_source "a run that reached the end does not say what instances it found" \
  "$REPO/src/compiler/semantic/late_instances.iyi" \
  '    @@harvested = true' \
  '    @@harvested = false' \
  -- check_port_fn probe_many_port
if [ "$HOST_ID" = linux-x86_64 ] && [ -x /usr/bin/time ]; then
  mutate_compiler_source "a typing stands in memory beside the one that follows it" \
    "$REPO/src/compiler/compiler.iyi" \
    '      Compiler.forget_typed_program
      clear_dead_stack
      collect_garbage
      # The collection left addresses of its own in the zeroed stack. The frame of compile_once is laid over them, and in a
      # slot it never writes one would hold whatever the next run puts at that address: a type, and so the typed program.
      clear_dead_stack
      first_collection_budget unless CollectorGrowth.asked
      result = compile_once(root_filename)' \
    '      result = compile_once(root_filename)' \
    -- check_port_fn probe_memory_port
fi
mutate_compiler_source "a yield whose block ends in a leaf call is not untyped" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        if type_of?(node).nil? && @untyped_reasons[node]?.nil? && leaf_call_below?(blk.body)' \
  '        if false && type_of?(node).nil? && @untyped_reasons[node]?.nil? && leaf_call_below?(blk.body)' \
  -- check_port_fn leaf_yield_port
mutate_compiler_source "a proc literal in a class method of a generic class has no class owner" \
  "$REPO/src/compiler/lower/proc.iyi" \
  '  if (frame.is_a?(NonGenericClassType) || frame.is_a?(NonGenericModuleType) || frame.is_a?(GenericClassType) || frame.is_a?(EnumType)) && !frame.is_a?(NilType) && low.current_context.vars["self"]?.nil?' \
  '  if (frame.is_a?(NonGenericClassType) || frame.is_a?(NonGenericModuleType) || frame.is_a?(EnumType)) && !frame.is_a?(NilType) && low.current_context.vars["self"]?.nil?' \
  -- check_port_fn generic_meta_proc_port
# A block's input and a generic's argument written under free variables are the virtual type of a class with subclasses.
mutate_compiler_source "a captured block's input is the class written, not its virtual type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        types << TypeQueries.virtual_type(lookup_def_return(input, rec_type, definition))' \
  '        types << lookup_def_return(input, rec_type, definition)' \
  -- check_port_fn virtual_args_port
mutate_compiler_source "a generic's argument under a free variable is the class written, not its virtual type" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  $'          # A generic\'s argument is held as its virtual type, as the lookup of the same text outside a generic def holds it.\n          args << TypeQueries.virtual_type(arg.as(Type))' \
  '          args << arg.as(Type)' \
  -- check_port_fn virtual_args_port
# A default's restriction binds the free variables it names for the body (`response : M.class = Nil`).
mutate_compiler_source "a default's restriction binds no free variable for the body" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      bound.each { |name, type| recorded[name] = type unless recorded.has_key?(name) }' \
  '      bound.each { |name, type| recorded[name] = type if false }' \
  -- check_port_fn free_metaclass_named_port
# A free variable under `.class` binds from a named argument.
mutate_compiler_source "a metaclass restriction with a bound variable is looked up without the binding" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      inner = ArgRestriction.lookup_free(ts, scope, node.as(Metaclass).name, owner, bound, self_type)' \
  '      inner = ArgRestriction.lookup_bound(ts, scope, node.as(Metaclass).name, owner, self_type)' \
  -- check_port_fn typing_port rare_restrictions
# The requirements of an iyi.mod: a package reads only its own checkout and the standard library; a short name is the package's
# own inside it; MVS takes the highest minimum; a module lives under its package's name; the tree hash is the whole file list; a
# replaced module builds from its directory; an import resolves in the package it is written in; a file reaches the names it
# imported.
mutate_compiler_source "a package's import reads the program's own files" \
  "$LOADER_SRC" \
  '    relative = inside_package ? nil : @project_root' \
  '    relative = @project_root' \
  -- check_port_fn mod_packages_port
mutate_compiler_source "a package's short name is the program's" \
  "$LOADER_SRC" \
  '      table = names.as(Array(Tuple(String, String)))' \
  '      table = @mod_table' \
  -- check_port_fn mod_packages_port
mutate_compiler_source "minimal version selection takes the lowest minimum" \
  "$REPO/src/compiler/mod/resolver.iyi" \
  '      elsif (requirement.version <=> chosen_versions[at]) > 0' \
  '      elsif (requirement.version <=> chosen_versions[at]) < 0' \
  -- check_port_fn mod_packages_port
mutate_compiler_source "a package's modules live outside its package's name" \
  "$REPO/src/compiler/syntax/parser.iyi" \
  '    return segments if package.nil? || (segments.size > 0 && segments[0] == package)' \
  '    return segments' \
  -- check_port_fn mod_packages_port
mutate_compiler_source "the tree hash lists its files without line ends" \
  "$REPO/src/compiler/mod/sum.iyi" \
  '      list.update("#{file.hexfinal} #{kind} #{relative}\n")' \
  '      list.update("#{file.hexfinal} #{kind} #{relative}")' \
  -- check_port_fn mod_packages_port
mutate_compiler_source "a replaced module is fetched like any other" \
  "$REPO/src/compiler/mod/installer.iyi" \
  '      where = replaced[selection.path]?' \
  '      where = nil.as(String?)' \
  -- check_port_fn mod_packages_port
mutate_compiler_source "an import is resolved in no package" \
  "$LOADER_SRC" \
  '          key = ImportResolution.key(context ? context[0] : "", mod_path)' \
  '          key = ImportResolution.key("", mod_path)' \
  -- check_port_fn mod_packages_port
mutate_compiler_source "a file reaches every module the program holds" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return unless registered' \
  '    return' \
  -- check_port_fn mod_packages_port
mutate_compiler_source "a fetched checkout keeps its .git" \
  "$REPO/src/compiler/mod/fetcher.iyi" \
  '    FileUtils.rm_rf(File.join(staging, ".git"))' \
  '    File.join(staging, ".git")' \
  -- check_port_fn mod_fetch_port
mutate_compiler_source "a fetch ignores the mirror" \
  "$REPO/src/compiler/mod/fetcher.iyi" \
  '    if mirror = Program.env("IYI_MOD_MIRROR")' \
  '    if mirror = nil.as(String?)' \
  -- check_port_fn mod_fetch_port
# A call on an abstract leaf (no concrete class descends from it) has no type and no refusal.
mutate_compiler_source "a call on an abstract leaf is refused" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return false unless valueless?(rec_type)' \
  '    return false' \
  -- check_port_fn abstract_leaf_port
mutate_compiler_source "an untyped call on an abstract leaf is a node with no type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        return nil if reason == LEAF_CALL_REASON' \
  '        raise(reason) if reason == LEAF_CALL_REASON' \
  -- check_port_fn leaf_branch_port
mutate_compiler_source "a generic class nothing instantiates is no leaf" \
  "$REPO/src/compiler/types/types.iyi" \
  '      return instances.all? { |instance| abstract_leaf?(instance) }' \
  '      return false' \
  -- check_port_fn abstract_leaf_port
# The causes the scan of the database libraries found: each fixture's outcome rests on its own lines.
mutate_compiler_source "a receiverless call on a virtual self one subclass answers has that subclass as self" \
  "$REPO/src/compiler/lower/call.iyi" \
  '      if single_dispatch && owner.is_a?(VirtualType)
' \
  '      if false && single_dispatch && owner.is_a?(VirtualType)
' \
  -- check_port_fn virtual_self_single_port
mutate_compiler_source "a def several subclasses share has their class, virtual, as self" \
  "$REPO/src/compiler/lower/call.iyi" \
  '        if arm_receiver.is_a?(VirtualType)
          # The def several' \
  '        if false && arm_receiver.is_a?(VirtualType)
          # The def several' \
  -- check_port_fn virtual_self_single_port
mutate_compiler_source "a def declared to answer an error type has it virtual" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return virtual_contract(contract) if error_contract?(contract)
' \
  '    return contract if error_contract?(contract)
' \
  -- check_port_fn error_contract_virtual_port
mutate_compiler_source "a type lookup skips the unit the file that wrote the path does not reach" \
  "$REPO/src/compiler/types/lookup.iyi" \
  '      if found && !location.nil? && program.walled_unit?(location.as(Location), found.as(Type))
' \
  '      if false && found && !location.nil? && program.walled_unit?(location.as(Location), found.as(Type))
' \
  -- check_port_fn inherited_new_shadow_port
mutate_compiler_source "a type walk past a walled type ends at the program's imports" \
  "$REPO/src/compiler/types/lookup.iyi" \
  '    program.headerless_import?(name) || walled
' \
  '    walled
' \
  -- check_port_fn inherited_new_shadow_port
mutate_compiler_source "a recursive alias implements what its target does" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    if cycle_pair?(a, b)
      return false unless pair = cycle_expanded(a, b)
      return implements?(pair[0], pair[1])
    end
' \
  '    if cycle_pair?(a, b)
      return false
    end
' \
  -- check_port_fn recursive_alias_overload_port
mutate_compiler_source "a metaclass written in a spawn block names a type the walk meets" \
  "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    elsif node.is_a?(Metaclass)
' \
  '    elsif false && node.is_a?(Metaclass)
' \
  -- check_port_fn share_metaclass_port
mutate_compiler_source "HashLiteral#[]= replaces an equal key" \
  "$REPO/src/compiler/macros/collections.iyi" \
  '      if at = entries.index { |known| same?(known.key, args[0]) }' \
  '      if at = entries.index { |known| false }' \
  -- check_port_fn macro_hash_assign_port
mutate_compiler_source "a number named in a call of super keeps its own width" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'name, node.args, node, walk, false, false)' \
  'name, node.args, node, walk, false, false, false)' \
  -- check_port_fn named_overloads_port
mutate_compiler_source "a subclass is looked up with a number as wide as its parameter" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if converts_numbers?(node) && (arms = receiver_pass_arms(node, receiver, infer_class_vars, true))' \
  '    if node.args.empty? && (arms = receiver_pass_arms(node, receiver, infer_class_vars, true))' \
  -- check_port_fn named_overloads_port
mutate_compiler_source "a number the receivers of a call take as different types is not ambiguous" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      refuse_call(node, message)
      arms = nil' \
  '      message = nil' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_ambiguous_dispatch_refused.iyi" --prelude
mutate_compiler_source "a receiver is asked with the literal only when it has no def for the number" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    literal_pass = converting && @literal_pass && !call_node.obj.nil?' \
  '    literal_pass = false' \
  -- check_port_fn named_overloads_port
mutate_compiler_source "a splatted call of a proc is not ported" \
  "$REPO/src/compiler/lower/call.iyi" \
  '    unless splatted || written_in_order?(node, arguments)' \
  '    unless written_in_order?(node, arguments)' \
  -- check_port_fn named_overloads_port
mutate_compiler_source "a union of procs is no proc whose result nobody reads" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if proc_contract?(written, frozen)' \
  '    if written.is_a?(ProcInstanceType) && proc_contract?(written, frozen)' \
  -- check_port_fn named_overloads_port
mutate_compiler_source "a new without written arguments makes an instance at the splat's tuple" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      if i == generic.as(GenericClassType).splat_index && arg_type.is_a?(TupleInstanceType)' \
  '      if false && arg_type.is_a?(TupleInstanceType)' \
  -- check_port_fn class_splat_port
mutate_compiler_source "NamedTupleLiteral#[]= replaces an equal key" \
  "$REPO/src/compiler/macros/collections.iyi" \
  '      at ? (entries[at] = entry) : (entries << entry)' \
  '      entries << entry' \
  -- check_port_fn macro_hash_assign_port
mutate_compiler_source "TypeNode#[] of a named tuple reads its entry" \
  "$REPO/src/compiler/macros/methods.iyi" \
  '        if tn.name.starts_with?("NamedTuple(")
          return NilLiteral.new unless args.size == 1
' \
  '        if false && tn.name.starts_with?("NamedTuple(")
          return NilLiteral.new unless args.size == 1
' \
  -- check_port_fn macro_named_tuple_index_port
mutate_compiler_source "TypeNode#[] of a named tuple finds the entry by its name" \
  "$REPO/src/compiler/macros/methods.iyi" \
  '            return tuple_member(tn, i) if held == key
' \
  '            return tuple_member(tn, i) if held != key
' \
  -- check_port_fn macro_named_tuple_index_port
mutate_compiler_source "a named tuple type a macro writes quotes a key that is no plain name" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '        args << "#{quote_for_named_argument(a.name)}: #{type_arg_text(a.value, base)}"
' \
  '        args << "#{a.name}: #{type_arg_text(a.value, base)}"
' \
  -- check_port_fn macro_named_tuple_index_port
mutate_compiler_source "a named tuple type bound from a value quotes its keys" \
  "$REPO/src/compiler/semantic/macro_bindings.iyi" \
  'entries << "#{quote_for_named_argument(entry.name)}:#{entry.type.devirtualize.spelled}" }
' \
  'entries << "#{entry.name}:#{entry.type.devirtualize.spelled}" }
' \
  -- check_port_fn macro_named_tuple_index_port
mutate_compiler_source "a quoted key of a named tuple type is read without its quotes" \
  "$REPO/src/compiler/macros/methods.iyi" \
  '    literal.is_a?(StringLiteral) ? literal.as(StringLiteral).value : nil
' \
  '    literal.is_a?(StringLiteral) ? written : nil
' \
  -- check_port_fn macro_named_tuple_index_port
mutate_compiler_source "annotations come by annotation type" \
  "$REPO/src/compiler/macros/methods.iyi" \
  '    kinds.each { |kind| carried.each { |written| ordered << written if written.type_key == kind } }
' \
  '    carried.each { |written| ordered << written unless written.type_key == 0_u64 }
' \
  -- check_port_fn macro_annotation_kinds_port
mutate_compiler_source "a node the program has not seen has no annotations" \
  "$REPO/src/compiler/macros/methods.iyi" \
  '    carried.each { |written| kinds << written.type_key unless written.type_key == 0_u64 || kinds.includes?(written.type_key) }
' \
  '    carried.each { |written| kinds << written.type_key unless kinds.includes?(written.type_key) }
' \
  -- check_port_fn macro_annotation_kinds_port
mutate_compiler_source "a written instance's splat is placed by its generic" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '        facts.type_var_members = written_type_members(base, declared.is_a?(TypeNode) ? declared.name : "", g.type_vars)
' \
  '        facts.type_var_members = written_type_members(base, found ? found.name : "", g.type_vars)
' \
  -- check_port_fn macro_generic_queries_port
mutate_compiler_source "a generic struct a macro asks about is searched by its variables" \
  "$REPO/src/compiler/lower/layouts.iyi" \
  '  if type.is_a?(GenericClassType) && type.struct?
' \
  '  if false && type.is_a?(GenericClassType) && type.struct?
' \
  -- check_port_fn macro_generic_queries_port
mutate_compiler_source "a macro reads the metaclass of a union" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      facts.metaclass_of = -> : ASTNode? { metaclass_node(type, scope) } if type.macro_instance_metaclass
' \
  '' \
  -- check_port_fn union_class_macro_port
mutate_compiler_source "a number a union holds through a trait is cast to the number beside it" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '.any? { |own| arg_type.implements?(own) }' \
  '.any? { |own| own == arg_type }' \
  -- check_port_fn storage_places_port
mutate_compiler_source "a symbol written through a pointer is no member of its enum" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '  if member = symbol_enum_member_value(low, arg_node, param)' \
  '  if member = nil.as(Value?)' \
  -- check_port_fn storage_places_port
mutate_compiler_source "a number an atomic instruction takes keeps its own width" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '  passed_operand(low, node, left.as(Value), type.as(Type), elem)[0]' \
  '  left.as(Value)' \
  -- check_port_fn storage_places_port
mutate_compiler_source "a pointer to an object's variable is one to a copy" \
  "$REPO/src/compiler/lower/lower.iyi" \
  $'    if exp.is_a?(ReadInstanceVar)\n      codegen_pointerof' \
  $'    if false\n      codegen_pointerof' \
  -- check_port_fn storage_places_port
mutate_compiler_source "an uninitialized class variable needs an initializer" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'          declared.uninitialized = true\n' \
  '' \
  -- check_port_fn storage_places_port
mutate_compiler_source "a read constant whose value never comes is lowered" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $' if c_type.is_a?(NoReturnType)\n        end\n' \
  $' if false\n        end\n' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_const_noreturn_refused.iyi" --prelude
mutate_compiler_source "T.class of a T bound to a union" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    elsif bound_type.is_a?(UnionType)
' \
  '    elsif false && bound_type.is_a?(UnionType)
' \
  -- check_port_fn union_metaclass_port
mutate_compiler_source "a generic class in a union is named without its parameters" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '  def member_name : String
    to_s
  end
' \
  '' -- check_port_fn generic_class_union_port
mutate_compiler_source "a late instance over a metaclass is not made first" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  "ch == '|' || ch == '.'" \
  "ch == '|'" -- check_port_fn typing_port late_metaclass
mutate_compiler_source "a class variable guessed from a literal of a recursive alias loses the alias" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '    found = @program.remove_alias_if_simple(found)' \
  '    found = @program.remove_alias(found)' -- check_port_fn classvar_alias_literal_port
mutate_compiler_source "an old package spelling resolves in a path walk" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  ' || moved_package_item(first_name, path) if t.nil?' \
  ' if t.nil?' \
  -- check_port_fn moved_package_port
mutate_compiler_source "an old package spelling is warned about" \
  "$REPO/src/compiler/tools/compile_native.iyi" \
  '      if report = PortWarnings.report
' \
  '      if report = nil.as(String?)
' \
  -- check_port_fn moved_package_port
mutate_compiler_source "a generated new allocates a generic of any argument" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if node.generic_receiver && (refusal = unstored_allocation)' \
  '    if false && (refusal = unstored_allocation)' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_unstored_new_refused.iyi" --prelude
mutate_compiler_source "an alias holds a Pointer of any type" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return unless name == "Pointer" || name == "Tuple" || name == "Proc"' \
  '    return unless name == "Tuple"' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_unstored_pointer_alias_refused.iyi" --prelude
mutate_compiler_source "an instance variable holds a proc type of any argument" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        return hook.resolve_node(node, current_type) if args.any? { |m| !hook.unstored_refusal(m, "as proc argument").nil? }' \
  '' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_unstored_proc_ivar_refused.iyi" --prelude
mutate_compiler_source "a macro's union takes a bare generic" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      written_type_node(g)
' \
  '' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_macro_union_generic_refused.iyi" --prelude
mutate_compiler_source "a macro resolves a built-in generic of any argument" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        refuse_macro_arguments(written, scope)
' \
  '' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_macro_pointer_refused.iyi" --prelude
mutate_compiler_source "a macro's defer covers no declaration" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    refuse_declarations_under_defer(has_inline ? written : node.expressions)
' \
  '' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_macro_defer_def_refused.iyi" --prelude
mutate_compiler_source "a macro site's defer covers nothing" \
  "$REPO/src/compiler/semantic/inline_macros.iyi" \
  '    normalizer.site_pieces[n.object_id] = {n, inner} unless declarations.nil?
' \
  '' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_macro_defer_site_refused.iyi" --prelude
mutate_compiler_source "a defer covers the list a site's pieces joined" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  'has_inline ? written : node.expressions' \
  'node.expressions' \
  -- check_port_fn macro_defer_after_port
mutate_compiler_source "a defer a call in a macro site writes covers what follows the site" \
  "$REPO/src/compiler/semantic/inline_macros.iyi" \
  '      out << Expressions.of_defer_scope(scoped)' \
  '      out.concat(scoped)' \
  -- check_port_fn macro_defer_scope_port
mutate_compiler_source "a pre-expanded call's expansion is one a defer reaches past" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @macro_frames << MacroFrame.new(list, index, tree) if fresh' \
  '    @macro_frames << MacroFrame.new(list, index, tree)' \
  -- check_port_fn macro_defer_scope_port
mutate_compiler_source "a class body's expansion takes a nested call's defer to the body's end" \
  "$REPO/src/compiler/compiler.iyi" \
  '      runtime = [Expressions.of_defer_scope(runtime)] of ASTNode
' \
  '' \
  -- check_port_fn macro_defer_scope_port
mutate_compiler_source "a site's own list is flattened into the program's" \
  "$REPO/src/compiler/compiler.iyi" \
  ' && !node.defer_scope' \
  '' \
  -- check_port_fn macro_defer_scope_port
mutate_compiler_source "a hook's expansion covers what follows it" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  ' && !@program.hook_statements.includes?(exp.object_id)' \
  '' \
  -- check_port_fn macro_defer_after_port
mutate_compiler_source "a unit's two files are asked for their own imports alone" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      unit_imported_type?(scope, name)
' \
  '' \
  -- check_port_fn unit_two_files_port
mutate_compiler_source "a definition probe of a unit of two files meets no wall at its receiver" \
  "$REPO/src/compiler/semantic/definition_typing.iyi" \
  '    meet_wall(location, lookup_scope) if walled
' \
  '' \
  -- check_port_fn unit_two_files_port
mutate_compiler_source "a definition probe of a unit of two files meets no wall at its parameters" \
  "$REPO/src/compiler/semantic/definition_typing.iyi" \
  '      meet_wall(location, resolved) if walled
' \
  '' \
  -- check_port_fn unit_two_files_port
mutate_compiler_source "a call with a named leaf call argument is untyped" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      leaf_arg = named.any? { |arg| type_of?(arg.value).nil? && leaf_call_below?(arg.value) }
' \
  '      leaf_arg = named.any? { |arg| type_of?(arg.value).nil? && leaf_call?(arg.value) }
' \
  -- check_port_fn leaf_arguments_port
mutate_compiler_source "a proc that is a leaf call leaves what takes it untyped" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        if leaf_call_below?(block_arg)
' \
  '        if false
' \
  -- check_port_fn leaf_arguments_port
mutate_compiler_source "a captured block that is a leaf call is noted" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                captured_leaf = block_type.nil? && @dead_depth == 0 && leaf_call_below?(block_body)
' \
  '                captured_leaf = false
' \
  -- check_port_fn abstract_leaf_port
mutate_compiler_source "a captured block that nothing reaches, with no output written, is untyped" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                  block_type = @program.nil_type if notation.output.nil?
' \
  '' \
  -- check_port_fn abstract_leaf_port
mutate_compiler_source "a captured block with no type to give its call is taken" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                refuse_untyped_block(call_node || blk) if block_type.nil? && (captured_leaf || @dead_depth > 0)
' \
  '' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_untyped_block_refused.iyi"
mutate_compiler_source "a macro variable written with expressions is one per value" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '        key = "#{key}\u{0}#{entries.join("\u{0}")}"
' \
  '' \
  -- check_port_fn macro_var_exps_port
mutate_compiler_source "the metaclass of a generic class instance is written as a restriction" \
  "$REPO/src/compiler/types/lookup.iyi" \
  '    if base_type.is_a?(GenericClassInstanceType)
      # Hosted GenericClassInstanceType#metaclass' \
  '    if false && base_type.is_a?(GenericClassInstanceType)
      # Hosted GenericClassInstanceType#metaclass' \
  -- check_port_fn generic_metaclass_restriction_port
mutate_compiler_source "a macro resolves a written path to its type" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      if (cl.name == "resolve" || cl.name == "resolve?") && cl.args.empty? && cl.block.nil? && written_type?(receiver)
' \
  '      if false && (cl.name == "resolve" || cl.name == "resolve?") && cl.args.empty? && cl.block.nil? && written_type?(receiver)
' \
  -- check_port_fn macro_resolve_type_port
mutate_compiler_source "a macro's resolve? of a name that is no type is nil" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '        return NilLiteral.new if cl.name == "resolve?" && !(@path_lookup.nil? && @macro_def) && !resolves?(receiver)
' \
  '' \
  -- check_port_fn macro_resolve_type_port
mutate_compiler_source "a macro reads the type arguments of a written generic" \
  "$REPO/src/compiler/macros/nodes.iyi" \
  '    elsif node.is_a?(Generic)
      case method' \
  '    elsif node.is_a?(Generic)
      return nil if method == "type_vars"
      case method' \
  -- check_port_fn macro_resolve_type_port
mutate_compiler_source "a macro reads the members of a written union" \
  "$REPO/src/compiler/macros/nodes.iyi" \
  '      method == "types" ? list(node.types) : nil' \
  '      nil' \
  -- check_port_fn macro_resolve_type_port
mutate_compiler_source "a macro reads the name of a written generic" \
  "$REPO/src/compiler/macros/nodes.iyi" \
  '    elsif node.is_a?(Generic)
      case method' \
  '    elsif node.is_a?(Generic)
      return nil if method == "name"
      case method' \
  -- check_port_fn macro_resolve_type_port
mutate_compiler_source "a macro reads whether a written path is global" \
  "$REPO/src/compiler/macros/nodes.iyi" \
  '    if node.is_a?(Path)
      case method' \
  '    if node.is_a?(Path)
      return nil if method == "global?"
      case method' \
  -- check_port_fn macro_resolve_type_port
mutate_compiler_source "a macro variable is followed by its expressions" \
  "$REPO/src/compiler/syntax/parser.iyi" \
  $'        if advance_to_lcurly?\n          # Hosted looks past' \
  $'        if false && advance_to_lcurly?\n          # Hosted looks past' \
  -- check_port_fn macro_var_exps_port
mutate_compiler_source "a global path reads the old package spelling" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    imported_type_in(headerless_imports, name) || moved_package_item(name, written)' \
  '    imported_type_in(headerless_imports, name)' \
  -- check_port_fn moved_package_port
mutate_compiler_source "a module's restriction finds no name the module imports" \
  "$REPO/src/compiler/types/lookup.iyi" \
  '        found = imports_open ? program.imported_in_scope?(scope, name) : program.unit_imported_type?(scope, name)' \
  '        found = nil' \
  -- check_port_fn typing_port imports_apart
mutate_compiler_source "a restriction compared for the overload order is read with the imports of the file that wrote it" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    if imports = program.written_imports(path)
      program.current_imports = imports
    end
' \
  $'    program.current_imports = Hash(String, Type).new\n' \
  -- check_port_fn typing_port imports_apart
# No proof that TypeLookup#alias_value takes the imports of the file that wrote the alias: an alias it reads first is read on
# its own file's turn, where those are in force already (a name declared in a later file would take an import cycle, which is
# refused). AliasType's own reading of the written imports is what a program sees.
# A new generated from an inherited initialize is read in the class's own scope: its file's imports, then the names the files
# without a header import.
mutate_compiler_source "a new from an inherited initialize reads the initialize's file" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if node.is_a?(Def) && @program.typing_new?(node.as(Def))' \
  '    if false && node.is_a?(Def) && @program.typing_new?(node.as(Def))' \
  -- check_port_fn inherited_new_scope_port
mutate_compiler_source "a path reads no name the program's files imported that its own file declares" \
  "$REPO/src/compiler/types/lookup.iyi" \
  '      curr = program.headerless_import?(path.names[0]) if curr.nil?' \
  '      nil' \
  -- check_port_fn inherited_new_program_port
# A free variable only union restrictions write, which the argument met by another alternative, is not looked up.
mutate_compiler_source "a union restriction's free variable the argument did not bind is looked up" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '          deferred = true if CallMatch.written_by_unions_only?(definition, free_names[j])' \
  '          deferred = true if false' \
  -- check_port_fn free_nil_default_port
mutate_compiler_source "the entry is parsed after the prelude" "$REPO/src/compiler/loader.iyi" \
  '      parse_entry(cleaned_root)' '      nil' -- check_port_fn entry_first_port
mutate_compiler_source "a guessed method's return type is looked up with the imports of the call" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '      if imports = @program.written_imports(declared)' \
  '      if false && (imports = @program.written_imports(declared))' \
  -- check_port_fn guess_imports_port
mutate_compiler_source "a guess is looked up with the entry's imports" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '    program.current_imports = body.imports
    owner = owner_guesses_for(owners, body.type)' \
  '    program.current_imports = saved_imports
    owner = owner_guesses_for(owners, body.type)' \
  -- check_port_fn guess_imports_port
# The classes of a union a def with free variables answers are virtual types. What holds a union makes its members virtual too
# (types.iyi virtual_type): the check switches that rule off.
mutate_compiler_source "a union looked up with free variables holds plain classes" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      member = ArgRestriction.lookup_free(ts, scope, node.types[i], owner, bound, self_type)
      return member if member.is_a?(LookupError)
      members << TypeQueries.virtual_type(member.as(Type))' \
  '      member = ArgRestriction.lookup_free(ts, scope, node.types[i], owner, bound, self_type)
      return member if member.is_a?(LookupError)
      members << member.as(Type)' \
  -- mutation_with_line "$REPO/src/compiler/types/types.iyi" \
  '      if members.any? { |member| virtual_type(member) != member }' \
  '      if false' \
  check_port_fn free_union_virtual_port
# What a macro reads of the type a free variable names: its metaclass and its type arguments.
mutate_compiler_source "a free variable's type node reads no relatives" \
  "$REPO/src/compiler/semantic/macro_bindings.iyi" \
  '    facts = MacroTypeLinks.named(owner, result.facts.as(MacroTypeFacts))' \
  '    facts = result.facts.as(MacroTypeFacts)' \
  -- check_port_fn macro_type_class_port
mutate_compiler_source "a packed struct has space between its fields" \
  "$REPO/src/compiler/lower/typer.iyi" \
  '    @table.set_body(named, fields, TypeQueries.packed?(type))' \
  '    @table.set_body(named, fields, false)' \
  -- check_port_fn c_layouts_port
mutate_compiler_source "include in a C struct brings no fields" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'        include_c_struct(type, field.as(Include))\n' \
  '' \
  -- check_port_fn c_layouts_port
mutate_compiler_source "@[Extern] takes a positional argument" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'        raise_at(ann, "Extern annotation can\'t have positional arguments, only named arguments: \'union\'") unless ann.args.empty?\n' \
  '' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_extern_positional_refused.iyi" --prelude
mutate_compiler_source "@[Extern] takes any name" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'            raise_at(arg, "unknown Extern named argument, valid arguments are: \'union\'") unless arg.name == "union"\n' \
  '' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_extern_unknown_refused.iyi" --prelude
mutate_compiler_source "@[Extern(union: 5)] is a union" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'            unless value.is_a?(BoolLiteral)\n              raise_at(value, "Extern' \
  $'            if false\n              raise_at(value, "Extern' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_extern_union_refused.iyi" --prelude
mutate_compiler_source "a free variable's type node has no type arguments" \
  "$REPO/src/compiler/semantic/macro_bindings.iyi" \
  'type_var_lookup = -> : Array(MacroMemberNode)? { type_var_nodes(owner) }' \
  'type_var_lookup = -> { nil.as(Array(MacroMemberNode)?) }' \
  -- check_port_fn macro_type_class_port
# A block's input types are virtual types.
mutate_compiler_source "a block's input type is the plain class" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        types << TypeQueries.virtual_type(lookup_def_return(input, rec_type, definition))' \
  '        types << lookup_def_return(input, rec_type, definition)' \
  -- check_port_fn block_input_virtual_port
mutate_compiler_source "a union is stored into one of another alignment as it is" \
  "$REPO/src/compiler/lower/cast.iyi" \
  $'  if low.typer.align_of(to_ir) != low.typer.align_of(from_ir)\n' \
  $'  if false\n' \
  -- check_port_fn union_storage_port
mutate_compiler_source "the instance variable of a union's member is not converted to the union of them all" \
  "$REPO/src/compiler/lower/lower.iyi" \
  $'    member_value = upcast(low, member_value, own_type, node_type)\n' \
  '' \
  -- check_port_fn union_storage_port
mutate_compiler_source "an abstract struct is measured without its subclasses" \
  "$REPO/src/compiler/lower/layouts.iyi" \
  'remove_indirection(type.struct? ? TypeQueries.virtual_type(type) : type.devirtualize)' \
  'remove_indirection(type.struct? ? type : type.devirtualize)' \
  -- check_port_fn union_storage_port
# A lib's alias is the type it names in a fun's argument and return types; a typedef'd pointer is called as the pointer is.
mutate_compiler_source "a lib fun's argument type keeps the alias written" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        f.arg_types[i] = remove_alias_if_simple(f.arg_types[i])' \
  '        f.arg_types[i] = f.arg_types[i]' \
  -- check_port_fn lib_alias_port
mutate_compiler_source "a proc a fun takes keeps the function pointer as a pair" \
  "$REPO/src/compiler/lower/fun.iyi" \
  $'      param = proc_from_c(low, arg_type, param) if arg_type.is_a?(ProcInstanceType)\n' \
  '' \
  -- check_port_fn c_procs_port
mutate_compiler_source "a literal in a fun does not find the fun's parameter" \
  "$REPO/src/compiler/lower/lower.iyi" \
  $'  node.args.each_with_index { |arg, i| low.analysed.set_type(arg, rec.arg_types[i]) }\n' \
  '' \
  -- check_port_fn c_procs_port
mutate_compiler_source "a proc field of a C struct is read as a pair" \
  "$REPO/src/compiler/lower/instance_var.iyi" \
  $'  if TypeQueries.extern?(owner) && ivar_t.is_a?(ProcInstanceType)\n    return proc_from_c(' \
  $'  if false && ivar_t.is_a?(ProcInstanceType)\n    return proc_from_c(' \
  -- check_port_fn c_procs_port
mutate_compiler_source "a number a program's fun takes is not widened" \
  "$REPO/src/compiler/lower/call.iyi" \
  '            widened = arg_t' \
  '            widened = false && arg_t' \
  -- check_port_fn c_procs_port
mutate_compiler_source "a pointer to a lib's fun is not ported" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        return lib_fun_pointer(node, owner.as(LibType))' \
  '        return refuse(node, "not ported")' \
  -- check_port_fn c_procs_port
prove_mutation "a UInt32 equals nothing without std/int" \
  "$REPO/src/iyi/primitives.iyi" \
  '  {% for num in %w(Int8 Int16 UInt32 Int128 UInt128 Float32) %}' \
  '  {% for num in %w(Int8 Int16 Int128 UInt128 Float32) %}' \
  -- number_equality_shipped main || status=1
prove_mutation "two numbers no method compares are unequal" \
  "$REPO/src/iyi/number.iyi" \
  '    IyiNumberPair.refuse(self, other)' \
  '    false' \
  -- number_pairs_refused shipped || status=1
prove_mutation "a Float32 is said to be in std/int" \
  "$REPO/src/iyi/number.iyi" \
  '{% home = single ? "std/float" : "std/int" %}' \
  '{% home = "std/int" %}' \
  -- number_pairs_refused shipped || status=1
prove_mutation "a union with a part its method takes is refused" \
  "$REPO/src/iyi/number.iyi" \
  '{% unless A == other || prelude' \
  '{% unless prelude' \
  -- number_pairs_kept || status=1
prove_mutation "a Float32 key is one that every other collides with" \
  "$REPO/src/iyi/float.iyi" \
  '    widened.hash' \
  '    0.0.hash' \
  -- number_equality_shipped main || status=1
mutate_compiler_source "a C struct goes to a call as the variable it was read from" \
  "$REPO/src/compiler/lower/c_call.iyi" \
  $'  if value.type.pointer?\n    copy_value(low, room, value, type, true)' \
  $'  if value.type.pointer?\n    return value' \
  -- check_port_fn c_struct_values_port
mutate_compiler_source "a packed C struct ends before the padding of its last field" \
  "$REPO/src/compiler/ir/layout.iyi" \
  '      size = off + (t.packed_struct? ? alloc_size(f) : store_size(f)) # packed-keeps-field-padding' \
  '      size = off + store_size(f)' \
  -- check_port_fn c_struct_values_port
mutate_compiler_source "an addition to an atomic float answers what it wrote" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  $'  b.position_at_end(done)\n  b.bit_cast(held, operand.type)' \
  $'  b.position_at_end(done)\n  made' \
  -- check_port_fn atomic_float_port
mutate_compiler_source "the parser reads no mark of a name as_written wrote" \
  "$REPO/src/compiler/syntax/parser.iyi" \
  $'    path.iyi_synthetic = named\n    path.iyi_written = named' \
  '    path.iyi_written = false' \
  -- check_port_fn as_written_port
mutate_compiler_source "a written name is looked up with the macro's imports" \
  "$REPO/src/compiler/semantic/written_names.iyi" \
  '    @program.current_imports = @program.file_imports[file]? || @program.file_imports[normalize_path(file)]? || Hash(String, Type).new' \
  '    @program.current_imports = saved' \
  -- check_port_fn as_written_port
mutate_compiler_source "a name in an annotation above a type is looked up inside it" \
  "$REPO/src/compiler/semantic/written_names.iyi" \
  '    above ? (outer.is_a?(ModuleType) ? outer : @program) : @holder' \
  '    @holder' \
  -- check_port_fn as_written_port
mutate_compiler_source "a generic's named arguments keep the macro's meaning" \
  "$REPO/src/compiler/semantic/written_names.iyi" \
  '      named.each { |one| one.value = one.value.transform(self) }' \
  '      named.size' \
  -- check_port_fn as_written_port
mutate_compiler_source "a name appended to an answer passes the wall with it" \
  "$REPO/src/compiler/syntax/parser.iyi" \
  'named = written == stop - start' \
  'named = written >= 0 && stop > start' \
  -- check_port_fn as_written_port
mutate_compiler_source "a listed type that may not be named is asked its names" \
  "$REPO/src/compiler/semantic/written_names.iyi" \
  'if below != 0_u64 && (hidden = hidden_below(type, below))' \
  'if below == 1_u64 && (hidden = hidden_below(type, below))' \
  -- check_port_fn as_written_port
mutate_compiler_source "a node of any file is taken as written in the type" \
  "$REPO/src/compiler/semantic/written_names.iyi" \
  'if place.nil? || !written_here?(place)' \
  'if place.nil?' \
  -- check_port_fn as_written_port
mutate_compiler_source "a type the macro named is written out" \
  "$REPO/src/compiler/semantic/written_names.iyi" \
  'if relative.nil? || !node.relative' \
  'if relative.nil?' \
  -- check_port_fn as_written_port
mutate_compiler_source "a subclass is written out wherever it is declared" \
  "$REPO/src/compiler/semantic/written_names.iyi" \
  'if node.below != 0_u64 && (hidden' \
  'if node.below == 1_u64 && (hidden' \
  -- check_port_fn as_written_port
mutate_compiler_source "a subclass its module does not export is written out" \
  "$REPO/src/compiler/semantic/written_names.iyi" \
  '      return false if current.private?' \
  '      nil' \
  -- check_port_fn as_written_port
mutate_compiler_source "a private subclass of the listed class's own module is refused" \
  "$REPO/src/compiler/semantic/written_names.iyi" \
  'exported?(one) || same_module?(one, base)' \
  'exported?(one)' \
  -- check_port_fn as_written_port
mutate_compiler_source "the class object of a hidden type is named" \
  "$REPO/src/compiler/semantic/written_names.iyi" \
  '    return hidden_part(plain.as(MetaclassType).instance_type, base) if plain.is_a?(MetaclassType)' \
  '' \
  -- check_port_fn as_written_port
mutate_compiler_source "a listed type's private type argument is written" \
  "$REPO/src/compiler/semantic/written_names.iyi" \
  'plain.as(GenericInstanceType).type_args.each do |arg|' \
  'plain.as(GenericInstanceType).type_args.first(0).each do |arg|' \
  -- check_port_fn as_written_port
mutate_compiler_source "the subclasses of a root are relatives" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      return if name == "Object" || name == "Reference" || name == "Value" || name == "Struct" || name == "Enum"' \
  '      nil' \
  -- check_port_fn as_written_port
mutate_compiler_source "a type the macro names is asked what its file writes" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '    unless type.given' \
  '    if false' \
  -- check_port_fn as_written_port
mutate_compiler_source "the relatives of a type the macro names are given" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  'receiver.is_a?(TypeNode) && receiver.given' \
  'receiver.is_a?(TypeNode)' \
  -- check_port_fn as_written_port
mutate_compiler_source "the type an answer resolves to is none the program gave" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  'if AnswerPaths.answer?(receiver)' \
  'if false' \
  -- check_port_fn as_written_port
mutate_compiler_source "a proc pointer on an instance variable is not expanded" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if obj.nil? || obj.is_a?(Var) || obj.is_a?(InstanceVar) || obj.is_a?(ClassVar)' \
  '    if obj.nil? || obj.is_a?(Var)' \
  -- check_port_fn proc_pointers_port
[ "$HOST_OS" = windows ] || mutate_compiler_source "out of an instance variable writes a place nothing reads" \
  "$REPO/src/compiler/lower/call.iyi" \
  $'      if out_exp.is_a?(InstanceVar)\n' \
  $'      if false && out_exp.is_a?(InstanceVar)\n' \
  -- check_port_fn lib_out_port
mutate_compiler_source "a program's fun takes what C's functions take" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  ' && !own_fun_matches?(node, lib_fun)' \
  ' && false' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_own_fun_nil_refused.iyi" --prelude
mutate_compiler_source "a program's fun takes an out argument" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    node.args.each { |arg| return refuse(arg, "out can only be used with lib funs") if arg.is_a?(Out) }\n' \
  '' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_own_fun_out_refused.iyi" --prelude
mutate_compiler_source "a pointer to a method goes to C with its object" \
  "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  $'      raise_at(arg, "#{message} (closured vars: #{held})") if held.is_a?(Var)\n' \
  '' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_proc_pointer_c_refused.iyi" --prelude
mutate_compiler_source "a lib fun's return type keeps the alias written" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'      if declared = f.resolved_return\n        declared = remove_alias_if_simple(declared)' \
  $'      if declared = f.resolved_return' \
  -- check_port_fn lib_alias_port
mutate_compiler_source "a call on a typedef'd pointer looks the typedef up" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return typedef_arms(node, receiver, infer_class_vars, first_pass) if receiver.is_a?(TypeDefType)' \
  '' \
  -- check_port_fn lib_alias_port
# An argument past a lib fun's declared ones is widened as C's `...` takes it.
[ "$HOST_OS" = windows ] || mutate_compiler_source "a variadic argument goes to C as narrow as it is" \
  "$REPO/src/compiler/lower/call.iyi" \
  $'            passed << variadic_type(low, pt)\n            values << variadic_value(low, v.as(Value), pt)' \
  $'            passed << pt\n            values << v.as(Value)' \
  -- check_port_fn lib_varargs_port
# `T` of `class Pack(*T)` is the tuple of the arguments it takes, not the first of them.
mutate_compiler_source "a splatted type parameter names its first argument" \
  "$REPO/src/compiler/types/instances.iyi" \
  '        bound[name] = own ? type_args[at] : tuple_of(type_args[at, taken])' \
  '        bound[name] = type_args[at]' \
  -- check_port_fn class_splat_port
# A number a pointer's instruction takes is passed at its parameter's type.
mutate_compiler_source "a number a pointer's instruction takes keeps its own width" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '    if param = pointer_primitive_param(low, name, pt.as(Type))' \
  '    if param = nil.as(Type?)' \
  -- check_port_fn pointer_numbers_port
mutate_compiler_source "a realloc of untyped memory asks the size of a void" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '  size = low.builder.mul(count, sizeof_expr(low, low.typer.llvm_embedded_type(elem), count.type))' \
  '  size = low.builder.mul(count, sizeof_expr(low, low.typer.llvm_type(elem), count.type))' \
  -- check_port_fn pointer_numbers_port
# A Float32 literal is read as a single, not as a double rounded once more.
mutate_compiler_source "a Float32 literal is rounded to a double first" \
  "$REPO/src/compiler/lower/helpers.iyi" \
  '  return value if value == 0.0' \
  '  return value' \
  -- check_port_fn float32_literal_port
# The traits an impl gave a type are its parents at the impl's arguments.
mutate_compiler_source "a trait an impl gave a type is a generic parent not ported" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      if parent.is_a?(GenericTraitType)' \
  '      if false && parent.is_a?(GenericTraitType)' \
  -- check_port_fn alias_overload_trait_parent_port
mutate_compiler_source "a global path is not looked up in the program's ancestors" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    if found = lookup_path_item_in_parents(self, name)' \
  '    if found = (lookup_path_item_in_parents(self, name) if false)' \
  -- check_port_fn global_path_port
mutate_compiler_source "a global path reads no imported name" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    imported_type_in(headerless_imports, name) || moved_package_item(name, written)' \
  '    moved_package_item(name, written)' \
  -- check_port_fn global_path_port
mutate_compiler_source "a file with a header reaches the names the entry imported" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    if walled && !@total_mode && !@private_paths_unresolved && (message = import_wall_error?(path, found, current_type))' \
  '    if false && (message = import_wall_error?(path, found, current_type))' \
  -- check_port_fn global_path_port
mutate_compiler_source "a macro's global path meets the import wall" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      found = lookup_type_path?(path, scope, false)' \
  '      found = lookup_type_path?(path, scope, true)' \
  -- check_port_fn global_path_port
mutate_compiler_source "a macro reads an alias as no type" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        found = remove_alias(found)' \
  '        found = nil' \
  -- check_port_fn global_path_port
mutate_compiler_source "a type position's global path reads no imported name" \
  "$REPO/src/compiler/types/lookup.iyi" \
  '      curr = program.lookup_global_first(path.names[0], path)' \
  '      curr = program.lookup_type(path.names[0])' \
  -- check_port_fn global_path_port
mutate_compiler_source "a module met on the way out loses to the program's of its name" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        if !own && found.is_a?(ModuleType) && found.as(ModuleType).iyi_unit && !reach_known?(path.location)' \
  '        if !own && found.is_a?(ModuleType) && found.as(ModuleType).iyi_unit' \
  -- check_port_fn module_names_port
mutate_compiler_source "a path's first name meets no import wall" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      if found && walled_path?(path, found)' \
  '      if false && found && walled_path?(path, found)' \
  -- check_port_fn module_names_port
mutate_compiler_source "a later item of a path reads no import of the module" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '            curr = lookup_path_item_in_parents(c.as(ModuleType), name) || unit_imported_type?(c, name)' \
  '            curr = lookup_path_item_in_parents(c.as(ModuleType), name)' \
  -- check_port_fn module_names_port
mutate_compiler_source "a later item of a type position reads no import of the module" \
  "$REPO/src/compiler/types/lookup.iyi" \
  '      curr = find_item(owner.as(ModuleType), path.names[i], false) || program.unit_imported_type?(owner, path.names[i])' \
  '      curr = find_item(owner.as(ModuleType), path.names[i], false)' \
  -- check_port_fn module_names_port
mutate_compiler_source "a module around a call has it through a def of a module it extends" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    found.matches.all? { |match| own.any? { |definition| definition.object_id == match.definition.object_id } } ? found : @no_arms' \
  '    found' \
  -- check_port_fn scope_owned_port
mutate_compiler_source "a number is cast for a module around a call only after its defs are taken as written" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    cast_only = converting && walk == ArmWalk::Unit' \
  '    cast_only = false' \
  -- check_port_fn scope_owned_port
mutate_compiler_source "an exact answer kept without casts stands for a module lookup with them" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'walk == ArmWalk::Unit ? (autocast ? 256 : 128)' \
  'walk == ArmWalk::Unit ? 128' \
  -- check_port_fn scope_owned_port
mutate_compiler_source "a generic instance asks the imports its generic type body writes" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return generic unless typed_on_instance?(scope) && generic.is_a?(ModuleType)' \
  '    return generic' \
  -- check_port_fn scope_owned_port
mutate_compiler_source "a generic instance does not ask the module around its generic type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    enclosing = walks_out?(node) && typed_on_instance?(TypeQueries.instance_type(@current_type).devirtualize)' \
  '    enclosing = false' \
  -- check_port_fn scope_owned_port
mutate_compiler_source "the module around a file is asked before what the file imports" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      if imports = scope_import_defs(mod)
        if found = imported_arms' \
  '      if imports = (enclosing ? scope_import_defs(mod) : nil)
        if found = imported_arms' \
  -- check_port_fn root_names_port
mutate_compiler_source "a unit around a call is not asked what its own file imports" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return @program.unit_import_defs[scope.object_id]? if scope.iyi_unit' \
  '    return @program.current_import_defs if scope.iyi_unit' \
  -- check_port_fn root_names_port
mutate_compiler_source "an import's defs that take part of a call's types end the walk" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        if found = imported_arms(node, imports, infer_class_vars, autocast)
          return found if found.error || found.cover_all?' \
  '        if found = imported_arms(node, imports, infer_class_vars, autocast)
          return found if found.error || !found.empty?' \
  -- check_port_fn root_names_port
mutate_compiler_source "a third import of a called name is forgotten" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      table["#{name}:ambiguous"] = others ? others + defs : defs' \
  '      table["#{name}:ambiguous"] = others || defs' \
  -- check_port_fn root_names_port
mutate_compiler_source "a \`::\` call at a file's top level asks what the file imports" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return @program unless walks_out?(node)' \
  '' \
  -- check_port_fn root_names_port
mutate_compiler_source "a number is cast for the module around a call that hosted only asks as written" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    converting = retried_with_casts?(call_node, levels, name) if converting && beyond_class && private_level.nil?' \
  '' \
  -- check_port_fn root_names_port
mutate_compiler_source "a name asks no import of a module around the file" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        found = imports_open ? imported_in_scope?(scope, first_name) : unit_imported_type?(scope, first_name)' \
  '        found = imports_open ? imported_in_scope?(scope, first_name) : nil' \
  -- check_port_fn outer_names_port
mutate_compiler_source "a written type asks no import of a module around the file" \
  "$REPO/src/compiler/types/lookup.iyi" \
  '        found = imports_open ? program.imported_in_scope?(scope, name) : program.unit_imported_type?(scope, name)' \
  '        found = imports_open ? program.imported_in_scope?(scope, name) : nil' \
  -- check_port_fn outer_names_port
mutate_compiler_source "a name written alone meets no import wall" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      if path.names.size == 1 && !@walls_lifted && !@total_mode && !@private_paths_unresolved && reach_known?(path.location) && (message = import_wall_error?(path, found, current_type, true))' \
  '      if false && (message = import_wall_error?(path, found, current_type, true))' \
  -- check_port_fn outer_names_port
mutate_compiler_source "a template's name meets the wall of the file that holds the macro" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    writer_name = artifact_of(location.filename)' \
  '    writer_name = artifact_of(location.import_file)' \
  -- check_port_fn template_names_port
# A require a `macro finished` hook writes: left in the tree it stops the lowering; unrecorded or read from the wrong
# directory it is refused; the file it would load first is refused by name.
mutate_compiler_source "a require a finished hook writes reaches the lowering" \
  "$REPO/src/compiler/compiler.iyi" \
  '        if top.is_a?(Require)' \
  '        if false' \
  -- check_port_fn finished_port
mutate_compiler_source "the requires of a finished hook are not recorded" \
  "$LOADER_SRC" \
  '        info.finished[entry.path] = named' \
  '        info.finished["!!#{entry.path}"] = named' \
  -- check_port_fn finished_port
mutate_compiler_source "a finished hook's require is read from the working directory" \
  "$LOADER_SRC" \
  'entry.base_dir || Loader.dirname(hook_file), @header_root' \
  'entry.base_dir || ".", @header_root' \
  -- check_port_fn finished_port
mutate_compiler_source "a file a finished hook loads first is read but not marked as the hook's" \
  "$LOADER_SRC" \
  '              loaded.hooked = true' \
  '              loaded.hooked = false' \
  -- check_port_fn finished_port

# The later of two reopened definitions of one method runs (compile_resolve_order exits 20, as hosted): the
# declarations pass loads the imports where they are written and the later def replaces the earlier. Keeping the
# earlier one runs 10. (The loader's @order does not decide this in the typed pipeline: it only lists the units. The
# old "wrong resolver resolution order" mutation, loader.iyi `@order << clean_fn` to `@order = [clean_fn] + @order`,
# was measured at fdb115908 on Linux: compile_resolve_order still exits 20, compile_order, compile_diamond,
# compile_arith and compile_top_level run as before, and compile_require_order is refused at load, which a check
# counts as an invalid mutant; it is not decisive, so it is not kept.)
mutate_compiler_source "a reopened method keeps its earlier definition" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '          l[i] = a_def' \
  '          l[i] = old' \
  -- check_compile_rc "$REPO/bench/fixtures/compile_resolve_order.iyi" 20

# A declaration inside an expression is refused (hosted check_outside_exp); a type body, a list, a macro's expansion and a
# constant's own assignment are not expressions around what they declare.
TOP_LEVEL_SRC="$REPO/src/compiler/semantic/top_level.iyi"
mutate_compiler_source "a declaration in a block, a branch or a value is accepted" \
  "$TOP_LEVEL_SRC" \
  '      raise_at(node, what) if what' \
  '      nil' \
  -- check_dynamic_declarations
mutate_compiler_source "a macro's expansion is read inside the call that wrote it" \
  "$TOP_LEVEL_SRC" \
  '    @in_expression = @in_expression - 1 if call_site' \
  '    nil' \
  -- check_dynamic_declarations
mutate_compiler_source "a list of declarations is an expression around them" \
  "$TOP_LEVEL_SRC" \
  '    return false if node.is_a?(Expressions) || node.is_a?(LibDef)' \
  '    return false if node.is_a?(LibDef)' \
  -- check_dynamic_declarations
mutate_compiler_source "a constant written in an expression is not refused" \
  "$TOP_LEVEL_SRC" \
  '    return "can'"'"'t declare constant dynamically" if node.is_a?(Assign) && node.as(Assign).target.is_a?(Path)' \
  '    nil' \
  -- check_dynamic_declarations
mutate_compiler_source "an instance variable assigned in a type body's block is accepted" \
  "$TOP_LEVEL_SRC" \
  '    if node.target.is_a?(InstanceVar) && @in_expression > 1' \
  '    if false' \
  -- check_dynamic_declarations

# A class variable assigned in a block of a type body is no initializer (hosted ClassVarsInitializerVisitor reaches
# statements, calls and macros, not blocks).
# The nesting test is read twice (initializer_here?, which keeps the value of a variable's declaration, and the test that
# marks the variable as directly assigned): the proof takes both away.
mutate_compiler_source "a class variable assigned in a block of a type body is its initializer" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '  def initializer_here? : Bool
    @outside_def && @initializer_nest == 0
  end

  # Hosted type_guess_visitor.cr:296-307 records only guesses for class
  # variables that have no written declaration. Multiple guesses are merged.
  # The initializer is the last class-body value, guessed or not: hosted
  # takes it from the class body (class_vars_initializer_visitor.cr), not
  # from the guess, so a later `@@x = (A.f &+ 0)` replaces an earlier `@@x = 1`.
  def assign_class_var(target : ClassVar, value : ASTNode) : Nil
    return nil if @og.owner.class_vars[target.name]?
    if @outside_def && @initializer_nest == 0 && !@og.class_direct.includes?(target.name)' \
  '  def initializer_here? : Bool
    @outside_def
  end

  # Hosted type_guess_visitor.cr:296-307 records only guesses for class
  # variables that have no written declaration. Multiple guesses are merged.
  # The initializer is the last class-body value, guessed or not: hosted
  # takes it from the class body (class_vars_initializer_visitor.cr), not
  # from the guess, so a later `@@x = (A.f &+ 0)` replaces an earlier `@@x = 1`.
  def assign_class_var(target : ClassVar, value : ASTNode) : Nil
    return nil if @og.owner.class_vars[target.name]?
    if @outside_def && !@og.class_direct.includes?(target.name)' \
  -- check_dynamic_declarations

# Hosted guess_type(Var) and the literals around it (instance_vars.iyi hosted_guess_nil?).
IVAR_SRC="$REPO/src/compiler/semantic/instance_vars.iyi"
mutate_compiler_source "a parameter with no type and no default is guessed from" \
  "$IVAR_SRC" \
  '      if @block_param == name && @args.has_key?(name)
        return type_node_system(@program).instances.proc_of([] of Type, @program.types["Void"])
      end
      return nil
' \
  '      if @block_param == name && @args.has_key?(name)
        return type_node_system(@program).instances.proc_of([] of Type, @program.types["Void"])
      end
      return @args.has_key?(name) ? @program.nil_type : nil
' -- check_ivar_guesses
mutate_compiler_source "a parameter's default value with no guess gives the parameter one" \
  "$IVAR_SRC" \
  '        return guess_type(default)
' \
  '        return guess_type(default) || @program.nil_type
' -- check_ivar_guesses
mutate_compiler_source "a block in an assignment's value is read for assignments" \
  "$IVAR_SRC" \
  '    return true if @value_depth == 0' \
  '    return true' \
  -- check_ivar_guesses
mutate_compiler_source "a tuple with an element that has no guess is guessed from" \
  "$IVAR_SRC" \
  '        found = guess_type(element)
        return nil if found.nil?
        types << found.as(Type)' \
  '        found = guess_type(element)
        next if found.nil?
        types << found.as(Type)' -- check_ivar_guesses
mutate_compiler_source "a proc literal with no return type is guessed from" \
  "$IVAR_SRC" \
  '    return nil if output.nil?
' \
  '    return type_node_system(@program).instances.proc_of([] of Type, @program.types["Void"]) if output.nil?
' -- check_ivar_guesses
mutate_compiler_source "one value for two variables is guessed from" \
  "$IVAR_SRC" \
  '          add_ivar_guess(name, types[index], target.location)
        else
          @og.ivar_unguessed << name unless @og.ivar_unguessed.includes?(name)
' \
  '          add_ivar_guess(name, types[index], target.location)
        else
          add_ivar_guess(name, @program.nil_type, target.location)
' -- check_ivar_guesses

# The guess pass reads a def written at the top level, and refuses what hosted's refuses there, called or not.
mutate_compiler_source "a top-level def is not read by the guess pass" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '    body.body.accept(TopLevelDefScan.new)' \
  '    nil' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_toplevel_def_cvar_refused.iyi"
mutate_compiler_source "a top-level class method's instance variable is not refused" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  $'    raise_at target, "@instance_vars are not yet allowed in metaclasses: use @@class_vars instead" if target.is_a?(InstanceVar) && @class_method\n' \
  $'    nil\n' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_toplevel_receiver_def_ivar_refused.iyi"
mutate_compiler_source "an instance variable a class method assigns is not refused" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  $'  def refuse_metaclass_ivar(target : ASTNode) : Nil\n    raise_at target, "@instance_vars are not yet allowed in metaclasses: use @@class_vars instead"\n  end' \
  $'  def refuse_metaclass_ivar(target : ASTNode) : Nil\n    nil\n  end' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_class_method_ivar_refused.iyi"
mutate_compiler_source "a class variable assigned in another's value is its initializer" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  $'    @initializer_nest = @initializer_nest + 1 if target.is_a?(ClassVar)\n    value.accept(self)\n    @initializer_nest = @initializer_nest - 1 if target.is_a?(ClassVar)\n' \
  $'    value.accept(self)\n' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_cvar_nested_value_refused.iyi"
mutate_compiler_source "a cast to a type no variable holds is not refused" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '  check_cant_use_types(owners)' \
  '  nil' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_ivar_cast_object_refused.iyi"
mutate_compiler_source "a cast to a union with Object is not refused" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        if (refusing = @merge_hook) && (message = refusing.unstored_refusal(t.as(Type), "in unions"))' \
  '        if false && (refusing = @merge_hook) && (message = refusing.unstored_refusal(t.as(Type), "in unions"))' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_ivar_cast_union_refused.iyi"

mutate_compiler_source "a bare trait with an associated type is stored, in a union and in an array" \
  "$REPO/src/compiler/types/lookup.iyi" \
  $'    if type.is_a?(GenericClassType) || type.is_a?(GenericModuleType) || type.is_a?(GenericTraitType)\n      return false' \
  $'    if type.is_a?(GenericClassType) || type.is_a?(GenericModuleType)\n      return false' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_trait_array_refused.iyi"
mutate_compiler_source "a trait with associated types written with its arguments is no generic type, in the type nodes" \
  "$REPO/src/compiler/semantic/type_nodes.iyi" \
  $'  unless base_type.is_a?(GenericClassType) || base_type.is_a?(GenericModuleType) || base_type.is_a?(GenericTraitType)' \
  $'  unless base_type.is_a?(GenericClassType) || base_type.is_a?(GenericModuleType)' \
  -- check_trait_generic_ok "$REPO/bench/fixtures/compile_trait_generic_ok.iyi"
mutate_compiler_source "a trait with associated types written with its arguments is no generic type, in the lookup" \
  "$REPO/src/compiler/types/lookup.iyi" \
  $'    unless base_type.is_a?(GenericClassType) || base_type.is_a?(GenericModuleType) || base_type.is_a?(GenericTraitType)' \
  $'    unless base_type.is_a?(GenericClassType) || base_type.is_a?(GenericModuleType)' \
  -- check_trait_generic_ok "$REPO/bench/fixtures/compile_trait_generic_ok.iyi"
mutate_compiler_source "a trait with associated types written with its arguments is no generic type, in the declaration pass" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      return nil if base.is_a?(GenericTraitType) || base.is_a?(AliasType)' \
  '      return nil if base.is_a?(AliasType)' \
  -- check_trait_generic_ok "$REPO/bench/fixtures/compile_trait_generic_ok.iyi"
mutate_compiler_source "an array of Object is a guess" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '      element = guess_lookup(written)
' \
  '      element = written_type?(written)
' -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_ivar_array_of_object_refused.iyi"
mutate_compiler_source "a call on a guessed receiver with no declared return type is unsure" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '    return nil if returned.empty?
' \
  '    return @program.nil_type if returned.empty?
' -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_ivar_tuple_index_refused.iyi"
mutate_compiler_source "a call on a constant is unsure" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '      return nil if obj_type.nil? || obj_type.is_a?(Const)
' \
  '      return nil if obj_type.nil?
      return guess_type(obj_type.as(Const).value) if obj_type.is_a?(Const)
' -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_ivar_constant_call_refused.iyi"
mutate_compiler_source "an assignment's value is unsure whatever it assigns" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '      return guess_type(node.as(Assign).value) if assigned.is_a?(Var)' \
  '      return @program.int32_type if assigned.is_a?(Var)' -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_cvar_opassign_refused.iyi"
mutate_compiler_source "a typed class variable's value is read for its assignments" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  $'    if var.is_a?(ClassVar) && @outside_def && (value = node.value)\n      note_hidden_assigns(value, true)\n    end' \
  $'    nil' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_cvar_typed_value_refused.iyi"
mutate_compiler_source "an instance variable read in a class method is typed as an instance's" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    if target_scope.is_a?(MetaclassType)\n      return refuse(node, "@instance_vars are not yet allowed in metaclasses: use @@class_vars instead")\n    end' \
  $'    nil' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_class_method_ivar_read_refused.iyi"

mutate_compiler_source "missed import in resolver" \
  "$LOADER_SRC" \
  'resolve_file(clean_res, clean_fn, entry.is_import, entry.is_import ? (host_raw || written) : nil, entry.is_import ? target.as(ImportTarget).expanded : nil)' \
  '# resolve_file(clean_res, clean_fn, entry.is_import, entry.is_import ? (host_raw || written) : nil, entry.is_import ? target.as(ImportTarget).expanded : nil)' \
  -- check_compile_rc "$REPO/bench/fixtures/compile_diamond.iyi" 52

# Each unit's top-level code is what the program runs: dropping it leaves compile_top_level's exit status at 0.
mutate_compiler_source "the declarations phase drops a unit's top-level code" \
  "$COMPILER_SRC" \
  '      runtime_by_unit[mod_info.filename] = runtime' \
  '      runtime_by_unit[mod_info.filename] = [] of ASTNode' \
  -- check_compile_rc "$REPO/bench/fixtures/compile_top_level.iyi" 42

# compile_raise.iyi left the parity set (see the note at the fixture list), so its
# runtime mutations no longer have a run to be caught by. The rescue refusal is
# proven below in its place.
prove_mutation "rescue refusal names ensure instead" \
  "$REPO/bench/fixtures/compile_rescue_refused.iyi" \
  'rescue' \
  'ensure' \
  -- check_refusal "$REPO/bench/fixtures/compile_rescue_refused.iyi" || status=1

# The rescue and ensure refusals are the oracle's sentences: a changed word must fail the refusal check.
mutate_compiler_source "corrupt the rescue refusal message" \
  "$HANDLERS_SRC" \
  '"iyi has no exceptions to rescue: an error' \
  '"iyi has no exceptions to catch: an error' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_rescue_refused.iyi"

mutate_compiler_source "corrupt the ensure refusal message" \
  "$HANDLERS_SRC" \
  '"iyi has no `ensure`: a panic' \
  '"iyi has no ensure: a panic' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/cg_raise.iyi"

# An enum already declared takes no member: dropping the refusal builds compile_enum_reopen.
mutate_compiler_source "an enum already declared takes a new member" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        raise("can'"'"'t reopen enum and add more constants to it") if existed' \
  '        nil' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_enum_reopen.iyi"

# A macro that writes members is a reopening's refusal too, and a reopening's base type is the enum's own.
mutate_compiler_source "an enum already declared takes the members a macro writes" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        raise("can'"'"'t reopen enum and add more constants to it") if existed' \
  '        raise("can'"'"'t reopen enum and add more constants to it") if false' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_enum_reopen_macro.iyi"
mutate_compiler_source "an enum reopened takes another base type" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        unless written == enum_type.base_type' \
  '        unless true' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_enum_base.iyi"

# An enum's base type is refused when it is no integer type, an alias of one or a namespaced type with an integer's name
# included: dropping the test builds compile_enum_alias_refused, naming the type by its name builds the other.
mutate_compiler_source "an enum takes any alias as its base type" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    raise_at(written, "enum base type must be an integer type") unless integer_primitive?(found)' \
  '    nil' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_enum_alias_refused.iyi"
mutate_compiler_source "an enum base type is an integer type by its name" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      return true if known && known.object_id == type.object_id' \
  '      return true if type.name == name' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_enum_alias_named_refused.iyi"

# The typing rules of 8g and TYPING_FIXTURES, each by the fixture that reads it.
mutate_compiler_source "a constant's number literal keeps its own type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if cast = autocast_number_literal(const.value, declared)' \
  '    if false && (cast = autocast_number_literal(const.value, declared))' \
  -- check_port_fn typing_port typed_const
mutate_compiler_source "a proc implements a proc type of the same arguments whatever it returns" \
  "$REPO/src/compiler/types/types.iyi" \
  '      return false unless @arg_types[i] == their.arg_types[i]
      i = i + 1
    end
    @return_type.is_a?(NoReturnType) ||' \
  '      return false unless @arg_types[i] == their.arg_types[i]
      i = i + 1
    end
    true || @return_type.is_a?(NoReturnType) ||' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_proc_covariant_refused.iyi" --prelude
mutate_compiler_source "a proc implements only a proc type of its own result" \
  "$REPO/src/compiler/types/types.iyi" \
  '      return false unless @arg_types[i] == their.arg_types[i]
      i = i + 1
    end
    @return_type.is_a?(NoReturnType) || their.return_type.is_a?(VoidType) || their.return_type.is_a?(NilType)' \
  '      return false unless @arg_types[i] == their.arg_types[i]
      i = i + 1
    end
    false' \
  -- check_port_fn typing_port proc_results
mutate_compiler_source "a variable a def read before it was given a wider proc keeps its type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    widen_field(var) if !var.read && !ClosuredHints.active.fields.empty?' \
  '    widen_field(var) if false' \
  -- check_port_fn typing_port widened_fields
mutate_compiler_source "a constant as a type argument is the type of its value" \
  "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '    number = known ? nil : measured_argument(visitor, arg) || lookup.number_argument(visitor.current_type, arg)' \
  '    number = arg.is_a?(NumberLiteral) ? arg : nil' \
  -- check_port_fn typing_port number_arguments
mutate_compiler_source "a range in a literal is a Range before the tuple it reads is asked" \
  "$REPO/src/compiler/semantic/literal_expander.iyi" \
  '  def transform(node : RangeLiteral) : ASTNode
    return node if visited_apart?(node)' \
  '  def transform(node : RangeLiteral) : ASTNode' \
  -- check_port_fn typing_port tuple_ranges
mutate_compiler_source "a tuple read by a constant range gives one member" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '  if primitive.tuple_range
    range_type' \
  '  if primitive.tuple_range && node.args[0].is_a?(Call)
    range_type' \
  -- check_port_fn typing_port tuple_ranges
mutate_compiler_source "a yield keeps the type its block had at that yield" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return nil if owner.nil? || !owner.widened_at.nil? || !yields_widened?(block)' \
  '    return nil if owner.nil? || !owner.widened_at.nil? || true' \
  -- check_port_fn typing_port yield_answers
mutate_compiler_source "a later yield that gives the block more leaves what the block did at the first" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        return true if type_of?(block.args[index]) != type' \
  '        return false if type_of?(block.args[index]) != type' \
  -- check_port_fn typing_port yield_answers
mutate_compiler_source "a loop typed again keeps what its last pass returned" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      returned.truncate(0, mark) if returned.size > mark' \
  '      nil' \
  -- check_port_fn typing_port yield_answers
mutate_compiler_source "a proc literal's parameter has the type the local it hides was declared" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    def_node.args.each { |arg| proc_declared.delete(arg.name) }' \
  '    nil' \
  -- check_port_fn typing_port proc_results
mutate_compiler_source "a typeof in a proc literal's type is looked up as a name" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'lookup_under(written, scope_self) unless TypeOfFinder.within?(written)' \
  'lookup_under(written, scope_self) if true' \
  -- check_port_fn typing_port proc_results
mutate_compiler_source "a member of the argument that Union(T, String) leaves is joined into T" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      return FreeBindings.bind_written_union(union, arg_type, free, bound, ts, scope, owner, self_type)' \
  '      return FreeBindings.bind_union(union, arg_type, free, bound, ts, scope, owner, self_type)' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "a class with subclasses is restricted by each alternative of a written Union" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '        return ArgRestriction.restrict_written_union(ts, scope, union, arg, owner, free, bound, self_type)' \
  '        return ArgRestriction.restrict_alternatives(ts, scope, union, arg, owner, bound, free, self_type)' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "a variable only a written Union names needs a binding" \
  "$REPO/src/compiler/semantic/match.iyi" \
  ' || (written.is_a?(Generic) && ArgRestriction.written_union?(written))' \
  '' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "an alias of a generic binds no variable" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    named.is_a?(AliasType) && TypeMerge.remove_alias(named) == generic' \
  '    false' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "an alias of NamedTuple takes a named tuple" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      return RestrictResult.no_match if ts.program.lookup_written_type?(node.name, scope).is_a?(AliasType)' \
  '      nil' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "a recursive alias among type arguments takes nothing" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    if allowed.is_a?(AliasType) && arg != allowed' \
  '    if false && allowed.is_a?(AliasType)' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "a value held as a generic module's instance is narrowed by the module" \
  "$REPO/src/compiler/types/intersect.iyi" \
  '      return t1 if t1.is_a?(GenericModuleInstanceType) && t1.generic_type == t2' \
  '      nil' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "a lib's typedef has no class value" \
  "$REPO/src/compiler/types/unification.iyi" \
  '    return type.as(TypeDefType).metaclass if type.is_a?(TypeDefType)' \
  '    nil' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "a lib's typedef has no place in a union" \
  "$REPO/src/compiler/lower/cast.iyi" \
  '  return store_in_union(low, union_type, union_pointer, value_type.typedef, value, fresh) if value_type.is_a?(TypeDefType)' \
  '  nil' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "a kept block's own local is one of the method behind a defer" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                @handler_vars = [] of LocalTable
                @handler_writes = [] of Set(String)' \
  '' \
  -- check_port_fn typing_port kept_block_locals
mutate_compiler_source "a list typed again keeps what its yields gave the block before" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          restore_blocks(pass.held_blocks)' \
  '          nil' \
  -- check_port_fn typing_port yield_answers
mutate_compiler_source "a loop typed again keeps what its yields gave the block before" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      restore_blocks(held_blocks)
      truncate_yields(yields_mark)
      if exits = block_exits' \
  '      truncate_yields(yields_mark)
      if exits = block_exits' \
  -- check_port_fn typing_port yield_answers
mutate_compiler_source "a block typed again keeps what its yields gave the block of its def before" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      restore_blocks(held_blocks)
      truncate_yields(yields_mark)
      accept_settled_body(blk.body)' \
  '      truncate_yields(yields_mark)
      accept_settled_body(blk.body)' \
  -- check_port_fn typing_port yield_answers
mutate_compiler_source "every variable of a loop is bound at once where a test kept a whole type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      one_by_one = @kept_unfalsy && pass <= SHRINKING_PASSES' \
  '      one_by_one = false' \
  -- check_port_fn typing_port loop_entries
mutate_compiler_source "a branch that ends in a loop without a break leaves the if none of its types" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        @unreachable = body_unreachable' \
  '        @unreachable = true' \
  -- check_port_fn typing_port loop_entries
mutate_compiler_source "a written generic module is met through a plain module by the type it names" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '        return RestrictResult.matched(restricted) if restricted && ArgRestriction.walk_reaches?(arg, allowed)' \
  '        return RestrictResult.matched(restricted) if restricted' \
  -- check_port_fn typing_port generic_module_walk
# No proof of the walk_reaches? and stands_for_subtypes? readings in ArgRestriction.restrict_argument below its
# writes_generic? branch: a written generic of its own arity is met through the parents there first, and another arity is
# refused where it is looked up.
mutate_compiler_source "any instance of the generic module the walk comes to stands for the written one" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      return found.any? { |instance| instance.object_id == allowed.object_id }' \
  '      return !found.empty?' \
  -- check_port_fn typing_port generic_module_walk
mutate_compiler_source "a written tuple's elements are not walked to" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '        return false if i < theirs.size && !ArgRestriction.walk_reaches?(type, theirs[i])' \
  '        return false if i > theirs.size' \
  -- check_port_fn typing_port generic_module_walk
mutate_compiler_source "a written named tuple's entries are not walked to" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '        return false if !taken.nil? && !ArgRestriction.walk_reaches?(entry.type, taken.as(Type))' \
  '        return false if taken.nil?' \
  -- check_port_fn typing_port generic_module_walk
mutate_compiler_source "a written arrow restricts a proc as the type it makes" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    if written.is_a?(ProcNotation) && (arg.is_a?(ProcInstanceType) || arg.is_a?(UnionType))' \
  '    if written.is_a?(ProcNotation) && free.size < 0' \
  -- check_port_fn typing_port arrow_parts
mutate_compiler_source "a macro's union written as a generic is not merged" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '        return merged.to_s == union.to_s ? union : merged' \
  '        return union' \
  -- check_port_fn typing_port macro_union_merged
mutate_compiler_source "a macro's union is merged before its aliases are read through" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        member = remove_alias?(member)
        return nil if member.nil?' \
  '        return nil if member.nil?' \
  -- check_port_fn typing_port macro_alias_union
mutate_compiler_source "a macro's union member answers for its generic, not the instance written" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  'instance.sized, instance.facts || member.facts, instance.member_facts)' \
  'instance.sized, member.facts, member.member_facts)' \
  -- check_port_fn typing_port macro_alias_union
mutate_compiler_source "a macro's written generic instance is no hierarchy where its generic has a class below it" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      below = generic.macro_subclasses' \
  '      below = type.macro_subclasses' \
  -- check_port_fn typing_port macro_generic_hierarchy
mutate_compiler_source "a macro's hierarchy of a generic instance keeps its type arguments" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      facts.type_var_members = [] of MacroMemberNode
      facts.type_var_lookup = nil' \
  '' \
  -- check_port_fn typing_port macro_generic_hierarchy
mutate_compiler_source "a macro's hierarchy has the instance of its class" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    # `instance` of `A+` is `A+`.
    facts.instance_of = -> : ASTNode? { hierarchy_node(base, nil) }' \
  '' \
  -- check_port_fn typing_port macro_generic_hierarchy
mutate_compiler_source "a generic instance's class object is never abstract" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    @instance_type.abstract?' \
  '    @instance_type.is_a?(ModuleType) && @instance_type.as(ModuleType).abstract?' \
  -- check_port_fn typing_port macro_generic_hierarchy
mutate_compiler_source "a hierarchy's class object is abstract as its class is" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    # Hosted VirtualMetaclassType is not abstract, whatever its instance is.
    facts.abstract = false' \
  '' \
  -- check_port_fn typing_port macro_generic_hierarchy
mutate_compiler_source "a macro's resolve of a union is put together as a written type is" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '        answer = receiver.is_a?(Union) ? resolved_union(receiver) : resolve_written_type(receiver)' \
  '        answer = resolve_written_type(receiver)' \
  -- check_port_fn typing_port macro_resolved_union
mutate_compiler_source "a resolved union of one member is a union" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '    return first if members.size == 1' \
  '' \
  -- check_port_fn typing_port macro_resolved_union
mutate_compiler_source "a union inside a resolved union is merged" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      members << (type.is_a?(Union) ? resolved_union(type) : resolve_written_type(type))' \
  '      members << resolve_written_type(type)' \
  -- check_port_fn typing_port macro_resolved_union
mutate_compiler_source "a member a resolved union holds twice is taken for instances not told apart" \
  "$REPO/src/compiler/macros/methods.iyi" \
  '            if !known.members_repeat && members.map' \
  '            if members.map' \
  -- check_port_fn typing_port macro_resolved_union
mutate_compiler_source "a resolved union's members keep the written order" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    held = held.sorted_by { |member| member[2] }' \
  '' \
  -- check_port_fn typing_port macro_resolved_union
mutate_compiler_source "a resolved union lists Nil first beside a hierarchy" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '!beside[0].facts.hierarchy && reference_union_member?(beside[1])' \
  'reference_union_member?(beside[1])' \
  -- check_port_fn typing_port macro_resolved_union
mutate_compiler_source "a resolved union lists Nil last beside a reference type" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '!beside[0].facts.hierarchy && reference_union_member?(beside[1])' \
  'false' \
  -- check_port_fn typing_port macro_resolved_union
mutate_compiler_source "a union inside a resolved union is compared as one of its members" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    node = written_union(UnionType.new(program, held.map { |member| member[1] }), program)' \
  '    node = written_union(UnionType.new(program, held.map { |member| member[1].is_a?(UnionType) ? member[1].as(UnionType).union_types.last : member[1] }), program)' \
  -- check_port_fn typing_port macro_resolved_union
mutate_compiler_source "a union with a member twice is the one that holds it once beside another" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  ' && theirs.all? { |their| @union_types.any? { |member| their.macro_same?(member) } }' \
  '' \
  -- check_port_fn typing_port macro_resolved_union
mutate_compiler_source "a union member holds no one pointer in a resolved union" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return type.union_types.all? { |one| reference_union_member?(one.devirtualize) } if type.is_a?(UnionType)' \
  '' \
  -- check_port_fn typing_port macro_resolved_union
mutate_compiler_source "a def's body asks resolve? before there is a program to look the name up in" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '!(@path_lookup.nil? && @macro_def) && !resolves?(receiver)' \
  '!resolves?(receiver)' \
  -- check_port_fn typing_port macro_resolved_union
mutate_compiler_source "the class of a class written as a type is Class" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      if node.name.is_a?(Metaclass) || (instance.is_a?(TypeNode) && instance.name.ends_with?(".class"))' \
  '      if false' \
  -- check_port_fn typing_port macro_resolved_union
mutate_compiler_source "the class of a generic module's instance has a superclass" \
  "$REPO/src/compiler/types/types.iyi" \
  '  # What a macro reads of it: hosted'\''s has `Object.class` above it, and is a class of no superclass.
  def macro_superclass : Type?
    nil
  end' \
  '' \
  -- check_port_fn typing_port macro_resolved_union
mutate_compiler_source "the class of a generic module's instance stands under its generic's" \
  "$REPO/src/compiler/types/types.iyi" \
  '  def macro_ancestry : Array(Type)
    [@program.object_type.metaclass] of Type
  end' \
  '' \
  -- check_port_fn typing_port macro_resolved_union
mutate_compiler_source "an alias of one generic instance is read as a union's member is" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '          return written.is_a?(Generic) ? resolve_written_type(written) : typed(resolve_written_type(written))' \
  '          return typed(resolve_written_type(written))' \
  -- check_port_fn typing_port macro_generic_hierarchy
mutate_compiler_source "a generic the program has not made is a class in a union's hierarchy" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      if generic.struct? ? generic.abstract? && !leaf : generic.abstract? || !leaf' \
  '      if !leaf && !generic.struct?' \
  -- check_port_fn macro_union_instances_refused
mutate_compiler_source "a union's name without its arguments keeps the mark of a hierarchy" \
  "$REPO/src/compiler/macros/methods.iyi" \
  "bare.includes?(\"+\") ? bare.split('+').join(\"\") : bare" \
  'bare' \
  -- check_port_fn typing_port macro_alias_union
mutate_compiler_source "a macro's hierarchy is private where its class is" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    facts.is_private = false
    facts.has_method_of' \
  '    facts.has_method_of' \
  -- check_port_fn typing_port macro_alias_union
mutate_compiler_source "a macro's generic instance is private where its generic is" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      facts.is_private = false unless facts.is_private.nil?' \
  '      facts.is_private = facts.is_private' \
  -- check_port_fn typing_port macro_alias_union
mutate_compiler_source "a yielded proc is asked to be a subtype of the written arrow" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                    fits = if !bt.is_a?(NoReturnType) && ArgRestriction.arrow_written?(out_node)' \
  '                    fits = if bt.is_a?(NoReturnType) && ArgRestriction.arrow_written?(out_node)' \
  -- check_port_fn typing_port proc_block_output
mutate_compiler_source "a proc of another result is taken for a written \`-> Nil\`" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                    fits = if !bt.is_a?(NoReturnType) && ArgRestriction.arrow_written?(out_node)' \
  '                    fits = if bt.is_a?(NoReturnType) && ArgRestriction.arrow_written?(out_node)' \
  -- check_port_fn proc_output_refused_port
mutate_compiler_source "a block typed before its callee's body keeps the subtype rule for an arrow" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      fits = if !block_type.is_a?(NoReturnType) && ArgRestriction.arrow_written?(output)' \
  '      fits = if block_type.is_a?(NoReturnType) && ArgRestriction.arrow_written?(output)' \
  -- check_port_fn typing_port proc_block_output
mutate_compiler_source "a written \`Proc(T)\` output is no arrow" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      return true if name.is_a?(Path) && name.names.size == 1 && name.names[0] == "Proc"' \
  '      return true if name.is_a?(Path) && name.names.size == 0 && name.names[0] == "Proc"' \
  -- check_port_fn typing_port proc_block_output
mutate_compiler_source "a macro's union of one generic's instances is one of them" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '        return instance_union(made)' \
  '        return made[0]' \
  -- check_port_fn typing_port macro_union_instances
mutate_compiler_source "a macro's union member the program made stands for every instance" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      shown = own.empty? ? made.select { |instance| same_generic?(member.name, instance.name) } : own' \
  '      shown = made.select { |instance| same_generic?(member.name, instance.name) }' \
  -- check_port_fn typing_port macro_union_instances
mutate_compiler_source "a macro's union with the instances written keeps the generic's order" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '    if replaced && (named.size > 2 || !nilable)' \
  '    if replaced && named.size < 0' \
  -- check_port_fn typing_port macro_union_instances
mutate_compiler_source "a macro lists instances beside each other that a union merges" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '    above.is_a?(TypeNode) && (above.name == "Reference" || above.name == "Struct")' \
  '    above.is_a?(TypeNode)' \
  -- check_port_fn macro_union_instances_refused
mutate_compiler_source "a macro answers for an instance of a generic with a class below it" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      !below.nil? && below.empty?' \
  '      true' \
  -- check_port_fn macro_union_instances_refused
mutate_compiler_source "an instance a macro writes is not one of its generic" \
  "$REPO/src/compiler/macros/methods.iyi" \
  '      return true if a.name.starts_with?(b.name[0, open + 1])' \
  '      return false if a.name.starts_with?(b.name[0, open + 1])' \
  -- check_port_fn typing_port macro_union_instances
mutate_compiler_source "a split body's lone \`defer\` is kept out of a list" \
  "$REPO/src/compiler/compiler.iyi" \
  '    body.size == 1 && body[0].is_a?(Defer) ? Expressions.new(body) : Expressions.from(body)' \
  '    Expressions.from(body)' \
  -- check_port_fn typing_port macro_body_defer
mutate_compiler_source "what a body that is one macro site runs is hoisted with its declarations" \
  "$REPO/src/compiler/compiler.iyi" \
  '      expansion = sites[node.object_id]?' \
  '      expansion = sites[0_u64]?' \
  -- check_port_fn typing_port macro_body_defer
mutate_compiler_source "a splat call's subclasses are asked by the splat as one argument" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if spread = @spread_calls[node]?' \
  '    if (spread = @spread_calls[node]?) && node.args.empty?' \
  -- check_port_fn typing_port splat_dispatch
mutate_compiler_source "a yielded block's result is not walked to the written output" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                             bt.subtype_of?(expected_ret) && ArgRestriction.walks_to?(out_node, bt, expected_ret)' \
  '                             bt.subtype_of?(expected_ret)' \
  -- check_port_fn generic_module_walk_refusals_port
mutate_compiler_source "a forwarded proc's result is not walked to the written output" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'unless return_fits?(proc_type.return_type, expected) && ArgRestriction.walks_to?(output, proc_type.return_type, expected)' \
  'unless return_fits?(proc_type.return_type, expected)' \
  -- check_port_fn generic_module_walk_refusals_port
mutate_compiler_source "what a generic class extends is not asked of its instance's metaclass" \
  "$REPO/src/compiler/types/types.iyi" \
  'return true if extended.any? { |parent| !parent.is_a?(ClassType) &&' \
  'return true if extended.any? { |parent| parent.is_a?(ClassType) &&' \
  -- check_port_fn typing_port generic_extend
mutate_compiler_source "what a generic superclass extends is not asked of a subclass instance's metaclass" \
  "$REPO/src/compiler/types/types.iyi" \
  '    above.is_a?(GenericClassInstanceType) && above.metaclass.subtype_of?(other)' \
  '    false' \
  -- check_port_fn typing_port generic_extend
mutate_compiler_source "a written generic module is walked to from an instance's metaclass through the unbound extend" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    type.is_a?(GenericClassInstanceMetaclassType) ? TypeIntersect.parents_of(type) : type.as(ModuleType).parents' \
  '    type.as(ModuleType).parents' \
  -- check_port_fn typing_port generic_extend
mutate_compiler_source "an instance metaclass's parents keep the parameters of what the generic extends" \
  "$REPO/src/compiler/types/intersect.iyi" \
  '        parents << TypeQueries.replace_type_parameters(extended, inst.type_vars) unless extended.is_a?(ClassType)' \
  '        parents << extended unless extended.is_a?(ClassType)' \
  -- check_port_fn typing_port generic_extend
mutate_compiler_source "an instance made records no include for what its generic extends at its parameters" \
  "$REPO/src/compiler/types/instances.iyi" \
  $'    include_in_inherited(inst)\n    record_extending(inst)\n' \
  $'    include_in_inherited(inst)\n' \
  -- check_port_fn typing_port generic_extend
mutate_compiler_source "an instance made before the extend was resolved records no include for it" \
  "$REPO/src/compiler/types/instances.iyi" \
  $'      record_extending(cached.as(GenericClassInstanceType))\n' \
  $'\n' \
  -- check_port_fn typing_port generic_extend
# No proof of CallMatch.restrict_unmade: a restriction that names an instance nothing made is met by the walk before it
# (ArgRestriction.never_made?, CallMatch.walked?), and where the instance is made, looking it up makes nothing. No program
# found tells the rule apart.
mutate_compiler_source "a type argument's written generic is made to be compared" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    if node.is_a?(Generic) && (unmade || ArgRestriction.writes_generic?(ts, scope, node))' \
  '    if node.is_a?(Generic) && free.size < 0' \
  -- check_port_fn typing_port unmade_generic
# No proof that a `super` in a def of a module nothing includes is set aside (visit_super): calls on such a module are left
# untyped, so its defs are not typed with the module as self.
# No proof that MainVisitor#leaf_call? takes a call with no type that is given a value of a generic class nothing made
# (given_never_made?): such a call is typed, and no program found leaves one without a type where it is asked.
mutate_compiler_source "an instance is no generic that a class above its own is an instance of" \
  "$REPO/src/compiler/types/types.iyi" \
  '      return true if @generic_type == other' \
  '      return @generic_type == other' \
  -- check_port_fn typing_port generic_extend
mutate_compiler_source "responds_to? of a narrowed generic counts the classes below it" \
  "$REPO/src/compiler/lower/call.iyi" \
  $'  return TypeFiltering.has_def?(written, name) if written.is_a?(GenericClassType)\n' \
  '' \
  -- check_port_fn typing_port generic_extend
mutate_compiler_source "a type test of a narrowed generic is decided over its instances" \
  "$REPO/src/compiler/types/indirection.iyi" \
  '    if filtered.nil? || (object.is_a?(GenericClassType) && TypeIntersect.common_descendent(program, object, tested).nil?)' \
  '    if filtered.nil?' \
  -- check_port_fn typing_port generic_extend
mutate_compiler_source "a type test value of a narrowed generic is read at run time" \
  "$REPO/src/compiler/lower/lower.iyi" \
  '  if obj_t.as(Type).is_a?(GenericClassType) && static_is_a(low, node) == false' \
  '  if false' \
  -- check_port_fn typing_port generic_extend
mutate_compiler_source "a generic's proc pointer with parameter types is expanded" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if obj.nil? || obj.is_a?(Var) || obj.is_a?(InstanceVar) || obj.is_a?(ClassVar) || (obj.is_a?(Generic) && node.args.empty?)' \
  '    if obj.nil? || obj.is_a?(Var) || obj.is_a?(InstanceVar) || obj.is_a?(ClassVar) || obj.is_a?(Generic)' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_typed_generic_pointer_refused.iyi" --prelude
# No proof that comparing two overloads makes their G(M) (place_by_strictness): with the making switched off the same
# refusal still comes, from another lookup of the restriction.
mutate_compiler_source "every alternative of a union is looked up as overloads are compared" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        break unless restriction_of?(member, second, owner, first_vars, second_vars)' \
  '        break if owner.nil?' \
  -- check_port_fn typing_port unmade_generic
mutate_compiler_source "a proc pointer on a generic is refused" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if obj.nil? || obj.is_a?(Var) || obj.is_a?(InstanceVar) || obj.is_a?(ClassVar) || (obj.is_a?(Generic) && node.args.empty?)' \
  '    if obj.nil? || obj.is_a?(Var) || obj.is_a?(InstanceVar) || obj.is_a?(ClassVar)' \
  -- check_port_fn typing_port module_generics
mutate_compiler_source "a parameter's union looks a G(M) with no size up whole" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '      by_parts = ArgRestriction.writes_unsized?(ts, defining, written, owner, self_type) ? CallMatch.restrict_by_parts(ts, defining, written, arg_type, owner, match_free, bound, self_type) : nil' \
  '      by_parts = ArgRestriction.writes_unsized?(ts, defining, nil, owner, self_type) ? CallMatch.restrict_by_parts(ts, defining, written, arg_type, owner, match_free, bound, self_type) : nil' \
  -- check_port_fn typing_port unmade_generic
# No proof of the two readings of ArgRestriction.writes_unsized? for a named argument and for a metaclass: nothing makes a
# G(M) with no size, so the walk takes a restriction that writes one first (never_made?).
# No proof of writes_unsized? for a union's alternative: nothing makes a G(M) with no size, so never_made? takes the
# alternative first.
mutate_compiler_source "a proc type over a G(M) with no size is looked up" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      return true if (node.inputs || [] of ASTNode).any? { |input| ArgRestriction.writes_unsized?(ts, scope, input, owner, self_type) }' \
  '      return false if owner.nil?' \
  -- check_port_fn typing_port unmade_generic
mutate_compiler_source "a block's output union asks the import wall" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return lookup_def_return(node, owner, definition) if written.is_a?(Path)' \
  '    return lookup_def_return(node, owner, definition) if written.is_a?(ASTNode)' \
  -- check_port_fn typing_port required_imports
mutate_compiler_source "a yield's output union asks the import wall" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                  @program.walls_lifted = !out_node.is_a?(Path)' \
  '                  @program.walls_lifted = false' \
  -- check_port_fn typing_port required_imports
# No proof of register_module_includers' read of a superclass instance's modules: a call through the module reads them
# again, and no program found tells the two apart.
mutate_compiler_source "a call on a module nothing includes is typed" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return false if TypeIndirection.nothing_includes?(rec_type) && leaf_call_untyped?(node, rec_type)' \
  '      return false if rec_type.nil?' \
  -- check_port_fn typing_port valueless_calls
mutate_compiler_source "a def that ends in a call left untyped has no type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    body_ret = @program.no_return_type if body_ret.nil? && ends_valueless?(instantiated_def) && !pending_recursion?(instantiated_def)' \
  '    body_ret = @program.no_return_type if body_ret.nil? && pending_recursion?(instantiated_def) && !pending_recursion?(instantiated_def)' \
  -- check_port_fn typing_port valueless_calls
mutate_compiler_source "a dispatched arm that ends in a call left untyped types no call" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    ret_t = @program.no_return_type if ret_t.nil? && (pending_recursion?(instantiated_def) || ends_valueless?(instantiated_def))' \
  '    ret_t = @program.no_return_type if ret_t.nil? && pending_recursion?(instantiated_def)' \
  -- check_port_fn typing_port valueless_calls
mutate_compiler_source "a literal that holds a call left untyped is read" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        @untyped_reasons[node] = LEAF_CALL_REASON if leaf_call_below?(obj)' \
  '        @untyped_reasons[node] = LEAF_CALL_REASON if leaf_call?(obj)' \
  -- check_port_fn typing_port valueless_calls
mutate_compiler_source "a block parameter given a call left untyped is read before assignment" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    binds = !(yielded.any? { |value| value.nil? } && (@dead_depth > 0 || (node.is_a?(Yield) && leaf_call_below?(node))))' \
  '    binds = !(yielded.any? { |value| value.nil? } && @dead_depth > 0)' \
  -- check_port_fn typing_port valueless_calls
mutate_compiler_source "a yield of a call left untyped skips the def it is in" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      if @dead_depth == 0 && yielded.any? { |given| given.nil? } && leaf_call_below?(node)' \
  '      if @dead_depth == 0 && yielded.size < 0 && leaf_call_below?(node)' \
  -- check_port_fn typing_port valueless_calls
mutate_compiler_source "a type parameter's class object has no class methods" \
  "$REPO/src/compiler/lower/call.iyi" \
  '  unless inst.is_a?(NonGenericClassType) || inst.is_a?(NonGenericModuleType) || inst.is_a?(EnumType) || inst.is_a?(TraitType) || inst.is_a?(GenericClassType) || inst.is_a?(GenericModuleType) || inst.is_a?(AliasType) || inst.is_a?(NoReturnType) || inst.is_a?(VoidType) || inst.is_a?(TypeDefType) || inst.is_a?(TypeParameterType)' \
  '  unless inst.is_a?(NonGenericClassType) || inst.is_a?(NonGenericModuleType) || inst.is_a?(EnumType) || inst.is_a?(TraitType) || inst.is_a?(GenericClassType) || inst.is_a?(GenericModuleType) || inst.is_a?(AliasType) || inst.is_a?(NoReturnType) || inst.is_a?(VoidType) || inst.is_a?(TypeDefType)' \
  -- check_port_fn generic_superclass_port
mutate_compiler_source "a large element of a narrowed tuple is not copied" \
  "$REPO/src/compiler/lower/cast.iyi" \
  '    store_indirect_value(low, value, to_type, pointer, true)' \
  '    store_aligned(low, low.builder.const_zero(low.typer.llvm_type(to_type)), pointer)' \
  -- check_port_fn typing_port narrowed_values
mutate_compiler_source "a virtual type meets a written generic by the one instance written" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      unless ArgRestriction.stands_for_subtypes?(arg) || ArgRestriction.reads_written_arguments?(written)' \
  '      unless arg.is_a?(GenericModuleInstanceType) || ArgRestriction.reads_written_arguments?(written)' \
  -- check_port_fn typing_port generic_variance
mutate_compiler_source "a module or a trait value meets a written generic by the one instance written" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    arg.is_a?(VirtualType) || TypeIntersect.module_like?(arg)' \
  '    arg.is_a?(VirtualType)' \
  -- check_port_fn typing_port generic_variance
mutate_compiler_source "a metaclass restriction that names no type takes nothing" \
  "$REPO/src/compiler/semantic/match.iyi" \
  'written.is_a?(ProcNotation) || written.is_a?(Metaclass)' \
  'written.is_a?(ProcNotation)' \
  -- check_port_fn typing_port generic_variance
mutate_compiler_source "a union's alternative of what no value holds is read as a type" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  ' || alternative.is_a?(Generic) || ' \
  ' || ' \
  -- check_port_fn typing_port generic_variance
mutate_compiler_source "a _ inside a union restriction is read as a type" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  ' || alternative.is_a?(Underscore))' \
  ')' \
  -- check_port_fn typing_port generic_variance
mutate_compiler_source "an alias of two classes under one stays apart where defs are placed" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'      members = merged_classes(members)\n      return members.first if members.size == 1' \
  '      return members.first if members.size == 1' \
  -- check_port_fn typing_port generic_variance
mutate_compiler_source "a generic class's instance shares no class with another where defs are placed" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    generic.is_a?(GenericClassType) ? generic.superclass : nil' \
  '    nil' \
  -- check_port_fn typing_port generic_variance
mutate_compiler_source "a virtual type keeps apart what the members of a union type leave of it" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      return pieces.empty? ? nil : TypeMerge.merge_all(ts.program, pieces)' \
  '      return TypeIntersect.union_or_nil(ts.program, pieces)' \
  -- check_port_fn typing_port generic_variance
mutate_compiler_source "a class object by a type's name is met by its instance types" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  'return ArgRestriction.stands_under?(arg, allowed, 0) ? arg : nil if arg.is_a?(VirtualMetaclassType)' \
  '' \
  -- check_port_fn typing_port generic_variance
mutate_compiler_source "a class under a generic instance is under none of wider arguments" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '|| (ArgRestriction.stands_under?(arg, allowed, 0) ? arg : nil)' \
  '|| nil' \
  -- check_port_fn typing_port generic_variance
mutate_compiler_source "two virtual types meet by their exact type arguments" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  'if arg.is_a?(VirtualType) && allowed.is_a?(VirtualType)' \
  'if arg.is_a?(VirtualType) && allowed.is_a?(VirtualType) && arg == allowed' \
  -- check_port_fn typing_port generic_variance
mutate_compiler_source "what a union leaves a free name is merged into one type" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  'arg_type : TypeUnification.union_of(ts.program, TypeMerge.compact_types(ts.program, left))' \
  'arg_type : TypeMerge.merge_all(ts.program, left)' \
  -- check_port_fn typing_port generic_variance
mutate_compiler_source "a union inside a union restriction of what no value holds is read as a type" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  ' || alternative.is_a?(Union) || ' \
  ' || ' \
  -- check_port_fn typing_port generic_variance
mutate_compiler_source "an unbound instance is listed among the subclasses of its superclass" \
  "$REPO/src/compiler/types/instances.iyi" \
  '      if TypeQueries.unbound?(inst)' \
  '      if false' \
  -- check_port_fn typing_port generic_variance
mutate_compiler_source "a call on a generic class's value is typed for its unbound instance too" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        next if node.name != "class" && member.is_a?(GenericClassInstanceType) && TypeQueries.unbound?(member)' \
  '        next if node.name != "class" && member.is_a?(GenericClassInstanceType) && TypeQueries.unbound?(member) && first_pass' \
  -- check_port_fn typing_port generic_variance
mutate_compiler_source "a union with an alternative that names no type joins what it takes into their parent" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '    RestrictResult.matched(TypeIntersect.union_or_nil(ts.program, pieces).as(Type))' \
  '    RestrictResult.matched(TypeMerge.merge_all(ts.program, pieces))' \
  -- check_port_fn typing_port generic_variance
mutate_compiler_source "a macro's includers are those a call is typed over, no generic among them" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    @written_includers || [] of Type' \
  '    @including_types' \
  -- check_port_fn typing_port macro_listings
mutate_compiler_source "a macro reads a superclass's argument as the hierarchy" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      shape = node(argument.devirtualize, generic)' \
  '      shape = node(argument, generic)' \
  -- check_port_fn typing_port macro_listings
mutate_compiler_source "a macro's class object above a class under an instance is the generic's" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        return sc.generic_base ? metaclass_node(sc, scope) : nil' \
  '        return metaclass_node(sc, scope)' \
  -- check_port_fn macro_listing_refusals_port
mutate_compiler_source "a list is given without the instance it is short of" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return nil if unmade_instance_below?(type) || (all && found.any? { |sub| unmade_instance_below?(sub) })' \
  '' \
  -- check_port_fn macro_listing_refusals_port
mutate_compiler_source "an instance a generic class below makes is not seen" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      sub.is_a?(GenericClassType) && !sub.as(ClassType).superclass_node.nil? && instance_written?(sub)' \
  '      false' \
  -- check_port_fn macro_listing_refusals_port
mutate_compiler_source "a macro's resolve writes no instance" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '          note_written_generics(written, scope, nil)' \
  '' \
  -- check_port_fn macro_listing_refusals_port
mutate_compiler_source "an include writes no instance among its arguments" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    @program.note_written_generics(written, writer, writer.generic_type_vars) if written.is_a?(Generic)' \
  '' \
  -- check_port_fn macro_listing_refusals_port
mutate_compiler_source "a written instance is listed as its generic" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '          unmade_instance_facts(node, found)' \
  '' \
  -- check_port_fn macro_listing_refusals_port
mutate_compiler_source "a class object's subclasses are none" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      return type.as(MetaclassType).instance_type.macro_subclasses.empty? ? [] of ASTNode : nil' \
  '      return [] of ASTNode' \
  -- check_port_fn macro_listing_refusals_port
mutate_compiler_source "the ancestors of a class object hold the generic's" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return nil if found.any? { |ancestor| generic_class_object?(ancestor) }' \
  '' \
  -- check_port_fn macro_listing_refusals_port
mutate_compiler_source "a value asked of what never comes back is lowered in no block" \
  "$REPO/src/compiler/lower/lower.iyi" \
  '    resume_after_jump(low, node) if wants' \
  '    nil' \
  -- check_port_fn typing_port dead_jump
mutate_compiler_source "a read of what never comes back leaves its block open behind the jump" \
  "$REPO/src/compiler/lower/lower.iyi" \
  '  elsif low.current_fun.behind_jump' \
  '  elsif false' \
  -- check_port_fn typing_port dead_jump
mutate_compiler_source "a splat of what never comes back is given a def to call" \
  "$REPO/src/compiler/lower/call.iyi" \
  ' || !splatted_unmade(low, arg).nil? }' \
  ' }' \
  -- check_port_fn typing_port dead_jump
mutate_compiler_source "comparing two defs of a name writes no instance" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'    end\n    note_compared(first, second, owner, first_vars, second_vars)\n' \
  $'    end\n' \
  -- check_port_fn macro_listing_refusals_port
mutate_compiler_source "an alias's union is read as it is written" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        if value = written_instance?(found.as(AliasType)) || written_merge(found.as(AliasType))' \
  '        if value = written_instance?(found.as(AliasType))' \
  -- check_port_fn typing_port macro_written_merge
mutate_compiler_source "what an alias writes is not merged" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  ': typed(resolve_written_type(written))' \
  ': resolve_written_type(written)' \
  -- check_port_fn typing_port macro_written_merge
mutate_compiler_source "a union among a type's arguments keeps its classes" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '    resolved = written_type_node(node, true) || typed(resolved) if node.is_a?(Union)' \
  '    resolved = written_type_node(node, true) || resolved if node.is_a?(Union)' \
  -- check_port_fn typing_port macro_written_merge
mutate_compiler_source "a type argument is no hierarchy" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      made = typed(written_type?(arg) ? resolve_written_type(arg) : evaluate(arg))' \
  '      made = written_type?(arg) ? resolve_written_type(arg) : evaluate(arg)' \
  -- check_port_fn typing_port macro_written_merge
mutate_compiler_source "a class object's union is not merged" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      instance = typed(resolve_written_type(node.name))' \
  '      instance = resolve_written_type(node.name)' \
  -- check_port_fn typing_port macro_written_merge
mutate_compiler_source "a hierarchy is a class to a macro" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    facts.is_class = false
    facts.is_struct = false
    facts.annotation_of' \
  '    facts.annotation_of' \
  -- check_port_fn typing_port macro_written_merge
mutate_compiler_source "unrelated classes merge into Reference" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        return virtual_root?(step) ? step : nil if other.object_id == step.object_id' \
  '        return step if other.object_id == step.object_id' \
  -- check_port_fn typing_port macro_written_merge
mutate_compiler_source "an includer of a module stays beside it" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return first if module?(first) && second.macro_implements?(first) == true
    return second if module?(second) && first.macro_implements?(second) == true' \
  '' \
  -- check_port_fn typing_port macro_written_merge
mutate_compiler_source "two subclasses of one instance stay two" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '          return nil if generic_merge?(other, names[j], type, written[i].name)' \
  '' \
  -- check_port_fn macro_listing_refusals_port
mutate_compiler_source "a written instance's class object is its generic's" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  $'        node.name_class_object\n' \
  '' \
  -- check_port_fn typing_port macro_written_merge
mutate_compiler_source "a hierarchy is its class among a collection's elements" \
  "$REPO/src/compiler/macros/collections.iyi" \
  'a.as(TypeNode).hierarchy? == b.as(TypeNode).hierarchy? && ' \
  '' \
  -- check_port_fn typing_port macro_written_merge
mutate_compiler_source "a hierarchy is its class in a list compared" \
  "$REPO/src/compiler/macros/ast.iyi" \
  ' && hierarchy? == other.as(TypeNode).hierarchy?' \
  '' \
  -- check_port_fn typing_port macro_written_merge
mutate_compiler_source "a hierarchy is another type to ==" \
  "$REPO/src/compiler/macros/methods.iyi" \
  '    return a.as(TypeNode).same_type?(b.as(TypeNode)) if a.is_a?(TypeNode) && b.is_a?(TypeNode)
' \
  '' \
  -- check_port_fn typing_port macro_written_merge
mutate_compiler_source "a captured block in code that never runs closes over the variables it names" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                @dead_captured[blk] = literal_def if block_type.nil? && @dead_depth > 0 # dead-capture' \
  '                nil # dead-capture' \
  -- check_port_fn typing_port dead_capture
mutate_compiler_source "a block typed to no type at all is walked for what it closes over" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '    @found = true if @visitor.type_of?(node) || @visitor.untyped_reasons[node]? # entered-block' \
  '    @found = true if @visitor.type_of?(node) # entered-block' \
  -- check_port_fn typing_port dead_capture
mutate_compiler_source "a variable a test left no type is none the body of a defer's handler introduced" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        unless before_body.has_key?(name) || before_untyped.has_key?(name)' \
  '        unless before_body.has_key?(name)' \
  -- check_port_fn typing_port handler_narrowed_out
mutate_compiler_source "a call on a receiver with no type keeps the type an earlier pass gave it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        # that has none.
        @node_types.delete(node)
' \
  '        # that has none.
' \
  -- check_port_fn typing_port dead_flow_reads
mutate_compiler_source "a list typed again for a closured union keeps what its declarations were written" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          stale_declared_casts(pass.log_mark) if closured_widened' \
  '          stale_declared_casts(pass.log_mark) if false' \
  -- check_port_fn typing_port dead_flow_reads
mutate_compiler_source "a cleanup reads what the body of its handler read as a name no path assigned" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      @vars = handler_vars
      lose_read_type(before_untyped)
' \
  '      @vars = handler_vars
' \
  -- check_port_fn typing_port dead_flow_reads
mutate_compiler_source "what stands behind a handler reads what its cleanup read as a name no path assigned" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      @vars = after_body
      lose_read_type(before_untyped)
' \
  '      @vars = after_body
' \
  -- check_port_fn typing_port dead_flow_reads
mutate_compiler_source "a jump whose value reads a local with no type is lowered with that value" \
  "$REPO/src/compiler/lower/lower.iyi" \
  '  lower_untyped_expression(low, exp)
  true
end' \
  '  false
end' \
  -- check_port_fn typing_port dead_flow_reads
mutate_compiler_source "a block that returns a local with no type is no witness for the call it leaves untyped" \
  "$REPO/src/compiler/lower/helpers.iyi" \
  '  if node.is_a?(Return) || node.is_a?(Next)
    value = node.exp' \
  '  if node.is_a?(Next)
    value = node.exp' \
  -- check_port_fn typing_port dead_flow_reads
mutate_compiler_source "a kept block no value reaches is given an output with no type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                return nil if block_type.nil? && (@dead_depth > 0 || @speculation.blanks != captured_blanks)' \
  '                nil' \
  -- check_port_fn typing_port closured_dead
mutate_compiler_source "a branch that ends inside a value leaves the if none of its types" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    type.nil? || type.is_a?(NoReturnType)
  end' \
  '    true
  end' \
  -- check_port_fn typing_port unset_branches
mutate_compiler_source "a block typed again keeps its own locals of the pass before" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      blk_vars.delete_places(blk_vars.places_where { |name| !block_entry.has_key?(name) && !ctx.has_key?(name) })' \
  '' \
  -- check_port_fn typing_port block_own_locals
mutate_compiler_source "an instance is taken over whose writes go to a table nothing reads" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return false if held.nil? || held[1].object_id != table.object_id' \
  '      break if held.nil?' \
  -- check_port_fn typing_port block_own_locals
mutate_compiler_source "a parameter the block of a yield writes binds the instance to no table" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        tables << (own && own[arg.name]? != type_of?(arg) ? {arg.name, own} : nil)' \
  '        tables << nil' \
  -- check_port_fn typing_port block_own_locals
mutate_compiler_source "a write made again is none where its type is there already" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'held, nil, nil, 0, type) if @settle_depth > 0' \
  'held, nil, nil, 0, type) if @settle_depth > 0 && (held.nil? || @program.type_merge(held, type) != held)' \
  -- check_port_fn typing_port writes_made_again
mutate_compiler_source "a write made again is all its variable held in the pass thrown away" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        gave = undo.gave.as(Type)' \
  '        gave = types[undo.name]' \
  -- check_port_fn typing_port slot_of_passes
mutate_compiler_source "an instance typed ahead of the call of its block holds in it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  ' || local[1].scratch?' \
  '' \
  -- check_port_fn typing_port writes_made_again
mutate_compiler_source "an instance that took a stale one is none" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        if instance.stale' \
  '        if false' \
  -- check_port_fn typing_port writes_made_again
mutate_compiler_source "a read asks for a place for every type it is typed with" \
  "$REPO/src/compiler/lower/locals.iyi" \
  '!type.nilable? || slot_holds?(slot, low.analysed.program.nil_type)' \
  'slot_holds?(slot, type)' \
  -- check_port_fn typing_port slot_of_passes
mutate_compiler_source "a closure taken again as it was typed writes nothing" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '                if made = @speculation.captured[blk]?' \
  '                if made = nil.as(CapturedTyping?)' \
  -- check_port_fn typing_port slot_of_passes
mutate_compiler_source "a closure typed again has lists of its own for the values of breaks" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '@block_breaks = outer ? outer.block_breaks : ' \
  '@block_breaks = ' \
  -- check_port_fn typing_port writes_made_again
mutate_compiler_source "a read that begins the slot of a local gives it nothing" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  ' if unions.has_key?(name) || candidates.includes?(name)' \
  ' if unions.has_key?(name)' \
  -- check_port_fn typing_port writes_made_again
mutate_compiler_source "a closure assigns a local of its own for one first assigned in dead code" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '      home = @frame.awaiting?(name) || @frame' \
  '      home = @frame' \
  -- check_port_fn typing_port closure_first_in_dead_code
mutate_compiler_source "what a macro's text assigns is a local of the program's" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '  def visit(node : Macro) : Bool
    false' \
  '  def visit(node : Macro) : Bool
    true' \
  -- check_port_fn typing_port closure_macro_names
mutate_compiler_source "a captured local keeps every type an assignment had while the others were typed" \
  "$REPO/src/compiler/semantic/closured_hints.iyi" \
  '      given = program.type_merge(before, type) if @version >= REPLACES' \
  '      given = program.type_merge(before, type)' \
  -- check_port_fn typing_port captured_values
mutate_compiler_source "a generic class binds its variable to each argument's own type" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '    if signature.infer_class_vars && (generic = CallMatch.inferable_generic(ts.program, owner, defining, definition))
      free = FreeBindings' \
  '    if false && (generic = CallMatch.inferable_generic(ts.program, owner, defining, definition))
      free = FreeBindings' \
  -- check_port_fn typing_port bound_literals
mutate_compiler_source "a call whose block yields is taken again whatever it gave the block it yields to" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        entry << type_of?(arg)' \
  '        nil' \
  -- check_port_fn typing_port yield_answers
mutate_compiler_source "a variable of a splat that takes nothing is asked for" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '          deferred = true if splat && given < splat.as(Int32)' \
  '          deferred = true if false && splat' \
  -- check_port_fn typing_port bound_literals
mutate_compiler_source "a value beside a number that is cast has to be the whole union" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '        return type if existing.flow_name == type.flow_name || ts.restrict(type, existing)' \
  '        return type if existing.full_name == type.full_name' \
  -- check_port_fn typing_port bound_literals
mutate_compiler_source "a splat among type arguments is asked for its number" \
  "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '    known = arg.is_a?(Splat) || visitor.child_type(arg)' \
  '    known = visitor.child_type(arg)' \
  -- check_port_fn typing_port number_arguments
mutate_compiler_source "a number passed on after a written one is the written one" \
  "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '    number = known ? nil : measured_argument(visitor, arg) || lookup.number_argument(visitor.current_type, arg)' \
  '    number = lookup.number_argument(visitor.current_type, arg) unless known' \
  -- check_port_fn typing_port number_arguments
mutate_compiler_source "a local of a branch that ends keeps its type beside one that gives it none" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          dropped << i # dropped-by-the-merge' \
  '          nil' \
  -- check_port_fn typing_port unset_branches
mutate_compiler_source "a branch beside one that is a loop is lowered as if nothing read its value" \
  "$REPO/src/compiler/lower/lower.iyi" \
  '  codegen_node_of_kind(low, node)
  low.needs_value = wants' \
  '  codegen_node_of_kind(low, node)' \
  -- check_port_fn typing_port loop_branches
mutate_compiler_source "a proc in an instance variable's initializer has a local of its own for the one it closes over" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '      prepare_initializer(low, init.value)' \
  '      preallocate_locals(low, init.value, [] of String)' \
  -- mutation_with_line "$REPO/src/compiler/lower/primitives.iyi" \
  'import compiler/lower/locals::{prepare_initializer}' \
  'import compiler/lower/locals::{preallocate_locals}' \
  check_port_fn initializer_closures_port
mutate_compiler_source "a local of an initializer is stored as the first value it is given" \
  "$REPO/src/compiler/lower/locals.iyi" \
  '  low.current_context.var_unions = low.analysed.def_var_unions[value]?' \
  '  low.current_context.var_unions = nil' \
  -- check_port_fn typing_port initializer_locals
mutate_compiler_source "a local an initializer reads where nothing gave it a value is not nil" \
  "$REPO/src/compiler/lower/locals.iyi" \
  '  low.current_context.nil_resets = low.analysed.def_nil_resets[value]?' \
  '  low.current_context.nil_resets = nil' \
  -- check_port_fn typing_port initializer_locals
mutate_compiler_source "a dispatched call is worth nothing to what reads it" \
  "$REPO/src/compiler/lower/call.iyi" \
  '      store_aligned(low, inst, temp)
      low.last = temp' \
  '      store_aligned(low, inst, temp)
      low.last = low.analysed.dispatch_targets?(node).nil? ? temp.as(Value) : low.alloca(ir, "").as(Value)' \
  -- check_port_fn typing_port dispatched_tuples
mutate_compiler_source "a dispatched getter of a number leaves the address of the field" \
  "$REPO/src/compiler/lower/call.iyi" \
  '    arm_address = address && passed_by_value?(arm_ret)' \
  '    arm_address = address' \
  -- check_port_fn typing_port dispatched_results
mutate_compiler_source "a getter of a value narrowed to a generic class is read off the class no instance is" \
  "$REPO/src/compiler/lower/call.iyi" \
  '  owner = TypeIndirection.remove_indirection(owner) if owner.is_a?(GenericClassType) || owner.is_a?(AliasType)' \
  '' \
  -- check_port_fn typing_port generic_narrowing
mutate_compiler_source "a module's values take the room of the abstract struct that includes it, not of its subclasses" \
  "$REPO/src/compiler/lower/typer.iyi" \
  '      whole = TypeQueries.virtual_type(t)' \
  '      whole = t' \
  -- check_port_fn typing_port module_layouts
mutate_compiler_source "a proc of a class method reads no self" \
  "$REPO/src/compiler/lower/proc.iyi" \
  '    type.nil? || type.is_a?(MetaclassType)' \
  '    type.nil?' \
  -- check_port_fn typing_port class_self_procs
mutate_compiler_source "a proc carries no self of a class method several subclasses share" \
  "$REPO/src/compiler/lower/closure.iyi" \
  ' || st.is_a?(VirtualMetaclassType) || st.is_a?(ProcInstanceType))' \
  ' || st.is_a?(ProcInstanceType))' \
  -- check_port_fn typing_port class_self_procs
mutate_compiler_source "a proc of an enum's class method calls no other with an implicit self" \
  "$REPO/src/compiler/lower/proc.iyi" \
  ' || frame.is_a?(GenericClassType) || frame.is_a?(EnumType)) && !frame.is_a?(NilType)' \
  ' || frame.is_a?(GenericClassType)) && !frame.is_a?(NilType)' \
  -- check_port_fn typing_port class_self_procs
mutate_compiler_source "a module that extends itself is no value of its own type" \
  "$REPO/src/compiler/lower/typer.iyi" \
  '      whole = TypeQueries.virtual_type(t)' \
  '      next if t.is_a?(MetaclassType)
      whole = TypeQueries.virtual_type(t)' \
  -- check_port_fn typing_port module_layouts
mutate_compiler_source "a value of a module one abstract struct includes is the abstract struct itself" \
  "$REPO/src/compiler/types/indirection.iyi" \
  '        return including.is_a?(VirtualType) ? remove_indirection(including) : including' \
  '        return including' \
  -- check_port_fn typing_port module_layouts
mutate_compiler_source "the class of a value of a module one abstract class includes is the module's" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '    t1 = TypeIndirection.includers_value_type(t1)' \
  '' \
  -- check_port_fn typing_port module_layouts
mutate_compiler_source "a wide value of an abstract struct is widened as a reference is, its type id read ahead of it" \
  "$REPO/src/compiler/lower/cast.iyi" \
  '  value_type = TypeIndirection.remove_indirection(value_type)
  temp = low.alloca(low.typer.llvm_type(union_type), "")' \
  '  temp = low.alloca(low.typer.llvm_type(union_type), "")' \
  -- check_port_fn typing_port wide_virtual
# SPEC III.14: where an argument is kept, where a receiver's address is taken again, and where nothing is copied.
mutate_compiler_source "a dispatched call reads a struct a later argument changed" \
  "$REPO/src/compiler/lower/call.iyi" \
  '    raw = argument_as_written(low, value.as(Value), arg_types[i], arguments, i)' \
  '    raw = value.as(Value)' \
  -- check_port_fn argument_order_port
mutate_compiler_source "a yield gives a struct a later expression changed" \
  "$REPO/src/compiler/lower/block.iyi" \
  '    value = argument_as_written(low, v.as(Value), t.as(Type), node.exps, at)' \
  '    value = v.as(Value)' \
  -- check_port_fn argument_order_port
mutate_compiler_source "Proc#call reads a struct a later argument changed" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '    value = argument_as_written(low, left.as(Value), arg_type, node.args, at)' \
  '    value = left.as(Value)' \
  -- check_port_fn argument_order_port
mutate_compiler_source "a method called on the variable an earlier argument names changes nothing" \
  "$REPO/src/compiler/lower/argument_order.iyi" \
  '      @changes = true if mention.found' \
  '' \
  -- check_port_fn argument_order_port
mutate_compiler_source "a variable a pointer was taken to is changed by its name alone" \
  "$REPO/src/compiler/lower/argument_order.iyi" \
  '    scan.runs && address_taken?(low, name.as(String))' \
  '    false' \
  -- check_port_fn argument_order_port
mutate_compiler_source "the self of a method given a block is changed by its name alone" \
  "$REPO/src/compiler/lower/argument_order.iyi" \
  '        shared = true if name == "self" || name == "%scope"' \
  '' \
  -- check_port_fn argument_order_port
mutate_compiler_source "a method called on a thread-local struct writes the thread its argument left" \
  "$REPO/src/compiler/lower/call.iyi" \
  '  if placed && !block_ended?(low) && address_again?(low, node.obj.as(ASTNode), arguments)
    self_value = struct_address(low, node.obj.as(ASTNode), self_type.as(Type))
  end
  if block_ended?(low)' \
  '  if block_ended?(low)' \
  -- check_port_fn argument_receiver_port
mutate_compiler_source "a dispatched call on a thread-local struct writes the thread its argument left" \
  "$REPO/src/compiler/lower/call.iyi" \
  '&& passed_by_value?(runtime_type) && address_again?(low, receiver_node, arguments)' \
  '&& false' \
  -- check_port_fn argument_receiver_port
mutate_compiler_source "a C struct in a thread-local is set on the thread its value left" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '  if name == "struct_or_union_set" && !block_ended?(low) && address_again?(low, obj.as(ASTNode), node.args)' \
  '  if false' \
  -- check_port_fn argument_receiver_port
mutate_compiler_source "an argument no later one can change is copied" \
  "$REPO/src/compiler/lower/argument_order.iyi" \
  '  return value unless place.as(StoredPlace).changed_by?(low, arguments, index + 1)' \
  '' \
  -- check_port_fn argument_copies_port
mutate_compiler_source "a call that only reads is taken for one that writes" \
  "$REPO/src/compiler/lower/argument_order.iyi" \
  '    return true if reads_only?(node)' \
  '' \
  -- check_port_fn argument_copies_port
mutate_compiler_source "a proc of the program carries no self for a def of a module the program extends" \
  "$REPO/src/compiler/lower/proc.iyi" \
  '      if class_owner.nil? && carried.nil? && !frame.nil? && !frame.is_a?(SemanticProgram)' \
  '      if class_owner.nil? && carried.nil?' \
  -- check_port_fn typing_port extended_program
mutate_compiler_source "a call a class does not take passes over the modules the program extends" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'lookup_in.is_a?(SemanticProgram) ? declared_arm_levels(lookup_in, name, ArmWalk::Parents) : [lookup_in] of Type' \
  'false ? declared_arm_levels(lookup_in, name, ArmWalk::Parents) : [lookup_in] of Type' \
  -- check_port_fn typing_port extended_program
mutate_compiler_source "a file's private def comes after the one of a module the program extends" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    lookup_in.is_a?(SemanticProgram) ? file : nil' \
  '    lookup_in.is_a?(SemanticProgram) && declared_arm_levels(lookup_in, name, ArmWalk::Parents).empty? ? file : nil' \
  -- check_port_fn typing_port extended_program
mutate_compiler_source "a call on a generic class no instance is made of is typed on its type parameters" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        return false if rec_type.is_a?(GenericClassType) && leaf_call_untyped?(node, rec_type)' \
  '' \
  -- check_port_fn typing_port extended_program
mutate_compiler_source "a block visited again starts with what a statement in its body wrote" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        elsif !blk.declares?(name)' \
  '        elsif false' \
  -- check_port_fn typing_port emptied_values
mutate_compiler_source "a call typed again loses the values of its block's breaks" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if @settle_depth > 0 && (held = @block_breaks[block]?)' \
  '    if false && (held = @block_breaks[block]?)' \
  -- check_port_fn typing_port settled_breaks
mutate_compiler_source "a callee typed again loses which of its locals are read unset" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @nil_resets = reused_resets || Set(String).new' \
  '    @nil_resets = Set(String).new' \
  -- check_port_fn typing_port block_unset_locals
mutate_compiler_source "a reused instance does not make again the writes a pass thrown away took back" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          redo_settle_writes(writes)' \
  '          nil' \
  -- check_port_fn typing_port settled_breaks
mutate_compiler_source "a def of one statement is typed once" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    hinted = block && start_hinted(block)
    accept_settled_body(body.as(ASTNode))' \
  '    hinted = block && start_hinted(block)
    body.as(ASTNode).accept(self)' \
  -- check_port_fn typing_port settled_breaks
mutate_compiler_source "a variable a test leaves no type is the block's own where the block writes it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        old_untyped_locals.each_key { |name| writer_owners[name] = writer_storage unless writer_owners.has_key?(name) }' \
  '' \
  -- check_port_fn typing_port loop_branches
mutate_compiler_source "a loop left with a value that has no type yet is nil" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if given.empty? && (@speculation.depth > 0 || @dead_depth > 0)' \
  '    if false && given.empty?' \
  -- check_port_fn typing_port loop_branches
mutate_compiler_source "a variable given its value in a branch that ends is unset after the if" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        elsif !else_unreachable && !else_untyped.has_key?(name)
          merged = @program.nil_type' \
  '        elsif false
          merged = @program.nil_type' \
  -- check_port_fn typing_port unset_branches
mutate_compiler_source "every number among an instance's arguments is met by any other" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    number == argument ? RestrictResult.matched(number) : RestrictResult.no_match' \
  '    RestrictResult.matched(number)' \
  -- check_port_fn typing_port number_arguments
mutate_compiler_source "an arrow with a _ in it takes no proc" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '(alternative.is_a?(ProcNotation) || alternative.is_a?(Generic)' \
  '(alternative.is_a?(ProcNotation) && false || alternative.is_a?(Generic)' \
  -- check_port_fn typing_port arrow_restrictions
mutate_compiler_source "an arrow with a _ in it takes nothing of a \`**\`" \
  "$REPO/src/compiler/semantic/match.iyi" \
  'if restriction.error && (by_parts = CallMatch.restrict_by_parts(ts, defining, dsplat_restriction,' \
  'if false && (by_parts = CallMatch.restrict_by_parts(ts, defining, dsplat_restriction,' \
  -- check_port_fn typing_port arrow_restrictions
mutate_compiler_source "a written proc reads no free variable" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      return ArgRestriction.lookup_proc_bound(ts, scope, node, owner, self_type, bound)' \
  '      return ArgRestriction.lookup_bound(ts, scope, node, owner, self_type)' \
  -- check_port_fn typing_port arrow_restrictions
# Only an ELF link reads that list (native/driver.iyi undefined-iyi-fun): a PE or Mach-O one finds memcpy in the system's library.
[ "$HOST_OS" != linux ] || mutate_compiler_source "a prelude function a lib took the place of is still iyi's" \
  "$REPO/src/compiler/compiler.iyi" \
  '        @typed_iyi_funs << global.real_name unless node.body.nil? || global.dead' \
  '        @typed_iyi_funs << global.real_name unless node.body.nil?' \
  -- check_port_fn typing_port lib_over_prelude
mutate_compiler_source "a fun that returns Void must end in one" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        f.resolved_return = declared.is_a?(VoidType) ? nil_type : declared' \
  '        f.resolved_return = declared' \
  -- check_port_fn typing_port lib_over_prelude
mutate_compiler_source "named tuples compared through an alias are each other's restriction whatever their entries" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '          return false if at.nil? || !implements?(a.args[i], b.args[at])' \
  '          return false if at.nil?' \
  -- check_port_fn typing_port alias_order
mutate_compiler_source "a generic class types its variables' values inside itself" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  ' || (@generic_initializer && @current_def.nil?)' \
  '' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_generic_self_refused.iyi" --prelude
mutate_compiler_source "a def whose return type names an unbound variable is no overload for the call" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '            if (output = definition.return_type) && FreeBindings.mentions?(output, [free_names[j]])' \
  '            if false && (output = definition.return_type) && FreeBindings.mentions?(output, [free_names[j]])' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_unbound_return_refused.iyi" --prelude
mutate_compiler_source "a block's parameter written _ takes any value" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '            if input.is_a?(Underscore)
              refuse(blk,' \
  '            if false
              refuse(blk,' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_block_underscore_refused.iyi" --prelude
mutate_compiler_source "overloads are compared without counting their type arguments" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    if name.is_a?(Path) && (base = path_type(name, owner)) && (message = owner.program.wrong_argument_count?(written, base))' \
  '    if false && name.is_a?(Path) && (base = path_type(name, owner)) && (message = owner.program.wrong_argument_count?(written, base))' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_argument_count_refused.iyi" --prelude
mutate_compiler_source "a super drops what the overload it runs makes of its arguments" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'        take_match(node, arms.matches[0])\n      end\n      return arms.matches[0].definition' \
  $'        nil\n      end\n      return arms.matches[0].definition' \
  -- check_port_fn typing_port super_order
mutate_compiler_source "the self of a def of a lib's typedef is the type it names" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    typedef && scope && typedef.remove_typedef == scope ? typedef : scope' \
  '    scope' \
  -- check_port_fn typing_port typedef_self
mutate_compiler_source "\`self\` in a restriction of a def of a lib's typedef is the type it names" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        self_restriction = @lookup_self if (typedef = @lookup_self) && typedef.remove_typedef == owner' \
  '' \
  -- check_port_fn typing_port typedef_self
mutate_compiler_source "a generic written out takes a lib's typedef of its instance" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    return RestrictResult.no_match if arg.is_a?(TypeDefType) && ((written.is_a?(Generic)' \
  '    return RestrictResult.no_match if false && arg.is_a?(TypeDefType) && ((written.is_a?(Generic)' \
  -- check_port_fn typing_port typedef_self
mutate_compiler_source "a primitive computes with a lib's typedef as itself" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '  t1 = t1.remove_typedef unless name == "class"' \
  '' \
  -- check_port_fn typing_port typedef_self
mutate_compiler_source "a proc keeps no self of a lib's typedef" \
  "$REPO/src/compiler/lower/closure.iyi" \
  '  st = held.remove_typedef' \
  '  st = held' \
  -- check_port_fn typing_port typedef_self
mutate_compiler_source "a class method of a lib's typedef calls no other of its own" \
  "$REPO/src/compiler/lower/call.iyi" \
  $' || ct.is_a?(TypeDefType)\n' \
  $'\n' \
  -- check_port_fn typing_port typedef_self
mutate_compiler_source "a value of a lib's typedef of a struct has no fields" \
  "$REPO/src/compiler/lower/instance_var.iyi" \
  '  owner.is_a?(TypeDefType) ? owner_instance_vars(owner.remove_typedef) : nil' \
  '  nil' \
  -- check_port_fn typing_port typedef_self
mutate_compiler_source "a value of a lib's typedef of a struct is passed as a copy of itself" \
  "$REPO/src/compiler/lower/instance_var.iyi" \
  $'  s = st.as(Type).remove_typedef\n' \
  $'  s = st.as(Type)\n' \
  -- check_port_fn typing_port typedef_self
mutate_compiler_source "\`other.@x\` of a lib's typedef of a struct has no type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      owner = owner.remove_typedef\n' \
  '' \
  -- check_port_fn typing_port typedef_self
mutate_compiler_source "\`Union(C, Nil)\` of a bare generic takes no instance of it" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  $'    if node.is_a?(Generic) && (union = ArgRestriction.written_union?(node.as(Generic)))\n      return ArgRestriction.restrict_written_union(ts, scope, union, arg_type' \
  $'    if node.is_a?(Generic) && (union = ArgRestriction.written_union?(node.as(Generic))) && FreeBindings.mentions?(node, free)\n      return ArgRestriction.restrict_written_union(ts, scope, union, arg_type' \
  -- check_port_fn typing_port alias_order
mutate_compiler_source "a number given to previous_def is cast to its parameter's type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    given = Match.new(match.definition, arg_types,' \
  '    given = Match.new(match.definition, match.arg_types,' \
  -- check_port_fn typing_port previous_arguments
mutate_compiler_source "a constructor's variable is bound to the recursive alias it is given" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      arg_types = plain.arg_types\n' \
  '' \
  -- check_port_fn typing_port alias_order
mutate_compiler_source "a union's alternative that does not fit binds its names" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      met = ArgRestriction.restrict_argument(system, home, alternative, arg_type, owner, all_free, bound, self_type)' \
  $'      FreeBindings.bind(alternative, arg_type, free, bound, ts, scope, owner, self_type)\n      met = ArgRestriction.restrict_argument(system, home, alternative, arg_type, owner, all_free, bound, self_type)' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "\`Union(A, B)\` written out goes before a def of a member" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      return true if name.is_a?(Path) && name.names.last == "Union" &&' \
  '      return true if false && name.is_a?(Path) && name.names.last == "Union" &&' \
  -- check_port_fn typing_port alias_order
mutate_compiler_source "a call that answers a block with no type is a value that can run" \
  "$REPO/src/compiler/lower/helpers.iyi" \
  '  !block.nil? && reads_untyped_local?(low, block.body)' \
  '  false' \
  -- check_port_fn typing_port narrowed_values
mutate_compiler_source "a defer cleanup's call with a block leaves the variables as the scope did" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    note_cleanup_renewal if node.block || node.block_arg\n' \
  '' \
  -- check_port_fn typing_port cleanup_entries
mutate_compiler_source "a defer cleanup's loop leaves the variables as the scope did" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'  def visit(node : While) : Bool\n    note_cleanup_renewal\n' \
  $'  def visit(node : While) : Bool\n' \
  -- check_port_fn typing_port cleanup_entries
mutate_compiler_source "a defer cleanup's block after an \`if\` gives the scope's variables every type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    swap && !swap.replaced ? swap : nil' \
  '    swap' \
  -- check_port_fn typing_port cleanup_entries
mutate_compiler_source "what a defer in a cleanup renews is not renewed for the scope" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        swap.renewed.each { |name| outer.renewed.add(name) }' \
  '' \
  -- check_port_fn typing_port cleanup_entries
mutate_compiler_source "an instance includes no module instance its superclass includes" \
  "$REPO/src/compiler/types/instances.iyi" \
  $'    include_in_inherited(inst)\n    record_extending' \
  '    record_extending' \
  -- check_port_fn typing_port inherited_includes
mutate_compiler_source "a value held as a module is the class it is taken as, whatever was made since" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '!= type.name_number(@program) && (may_grow?(type) || (' \
  '!= type.name_number(@program) && ((' \
  -- check_port_fn typing_port module_instances
mutate_compiler_source "a module gains no instances" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    return !generic_includers(type).empty? if TypeIndirection.includer_dispatch?(type)\n' \
  '' \
  -- check_port_fn typing_port module_instances
mutate_compiler_source "a named argument's instance is told by the type it is given" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'key_arg(key, named_type.as(Type), call_node, call_node.args.size + j, given)' \
  'KeyText.number(key, named_type.name_number(@program).to_u64)' \
  -- check_port_fn typing_port module_instances
mutate_compiler_source "a splat's element narrowed by a union binds nothing more" \
  "$REPO/src/compiler/semantic/match.iyi" \
  $'            narrowed = true unless answered.nil? || answered.as(Type) == element\n' \
  '' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "a named argument narrowed by a union binds nothing more" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '            narrowed = true if answered != named_arg.type' \
  '            nil' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "a double splat's argument narrowed by a union binds nothing more" \
  "$REPO/src/compiler/semantic/match.iyi" \
  $'              narrowed = true unless cast_taken || match_free.empty? || value == named_arg.type\n            end' \
  '            end' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "a recursive alias is related to no other restriction" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      return !expanded.nil? && restriction_of?(expanded[0], expanded[1])' \
  '      return false' \
  -- check_port_fn typing_port alias_overloads
mutate_compiler_source "the Nil beside one class with subclasses is the last" \
  "$REPO/src/compiler/types/unification.iyi" \
  $'            return NilableReferenceUnionType.new(program, [program.nil_type, not_nil_t] of Type)\n' \
  $'            return NilableReferenceUnionType.new(program, all_sorted)\n' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "an instance made before its superclass's include is resolved is no includer" \
  "$REPO/src/compiler/types/types.iyi" \
  $'is one (TypeInstances#include_in_inherited).\n  def add_including_type(type : Type) : Nil\n    return nil if type.is_a?(GenericClassType) || type.is_a?(GenericModuleType) || TypeQueries.unbound?(type)\n    return nil if @including_types.any? { |known| known.object_id == type.object_id }\n    @including_types << type\n    TypeQueries.all_subclasses(type).each { |sub| add_including_type(sub) if sub.is_a?(GenericClassInstanceType) }\n' \
  $'is one (TypeInstances#include_in_inherited).\n  def add_including_type(type : Type) : Nil\n    return nil if type.is_a?(GenericClassType) || type.is_a?(GenericModuleType) || TypeQueries.unbound?(type)\n    return nil if @including_types.any? { |known| known.object_id == type.object_id }\n    @including_types << type\n' \
  -- check_port_fn typing_port inherited_includes
# No proof for intersect.iyi's `return t1 if base.is_a?(GenericInstanceType) && t2.is_a?(GenericClassType) ...`: neither
# the fixtures nor a self-compile reaches it.
mutate_compiler_source "a block that reads a variable a loop's condition leaves no value has a type" \
  "$REPO/src/compiler/lower/block.iyi" \
  'if bt.nil? && reads_untyped_local?(low, block.body)' \
  'if false' \
  -- check_port_fn typing_port emptied_values
mutate_compiler_source "what a Nil def's body ends in is the call's value" \
  "$REPO/src/compiler/lower/call.iyi" \
  '&& answers_nil?(def_node)' \
  '&& answers_nil?(def_node) && false' \
  -- check_port_fn typing_port nil_answer
mutate_compiler_source "what a Nil def's body ends in is the call's value where a break gives the same type" \
  "$REPO/src/compiler/lower/call.iyi" \
  '&& answers_nil?(def_node)' \
  '&& answers_nil?(def_node) && !(ret.is_a?(UnionType) && ret.union_types.includes?(given))' \
  -- check_port_fn nil_answer_apart_port
mutate_compiler_source "a yield whose block leaves nothing is no value a test took away" \
  "$REPO/src/compiler/lower/helpers.iyi" \
  '    return false if writer.nil? || !given.is_a?(Compiler::Syntax::Ast::Block)' \
  '    return false if true || writer.nil? || !given.is_a?(Compiler::Syntax::Ast::Block)' \
  -- check_port_fn typing_port emptied_values
mutate_compiler_source "a variable a block nothing reaches gives its parameter is no longer there" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          blk_vars[name] = base' \
  '          nil' \
  -- check_port_fn typing_port emptied_values
mutate_compiler_source "a block's jump says nothing beside a value a test leaves no type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    partial = @speculation.depth > 0 || @dead_depth > 0' \
  '    partial = @speculation.depth > 0' \
  -- check_port_fn typing_port narrowed_values
mutate_compiler_source "a hash of a value a test leaves no type is not one" \
  "$REPO/src/compiler/lower/helpers.iyi" \
  '  when HashLiteral         then node.entries.flat_map { |entry| [entry.key, entry.value] }' \
  '' \
  -- check_port_fn typing_port narrowed_values
mutate_compiler_source "a number a trait of a union takes is cast to the number beside it" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '    return {value, arg_type} if param.as(UnionType).union_types.any? { |own| arg_type.implements?(own) }' \
  '    return {value, arg_type} if param.as(UnionType).union_types.any? { |own| own == arg_type }' \
  -- check_port_fn typing_port trait_union_numbers
mutate_compiler_source "a macro asks a union for its superclass in vain" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        facts.superclass_of = -> : ASTNode? { node(base, scope) }' \
  '' \
  -- check_port_fn typing_port union_relatives
mutate_compiler_source "a macro asks a union for its ancestors in vain" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        facts.ancestors_of = -> : Array(ASTNode)? { ([node(base, scope)] of ASTNode).concat(ancestor_nodes(base, scope) || [] of ASTNode) }' \
  '' \
  -- check_port_fn typing_port union_relatives
mutate_compiler_source "a macro asks a union for a method in vain" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '          base.macro_defs_named(name, found)' \
  '' \
  -- check_port_fn typing_port union_relatives
mutate_compiler_source "a tuple leaves its arguments out of its name" \
  "$REPO/src/compiler/types/types.iyi" \
  $'  def name_without_arguments : String?\n    to_s\n  end\n\n  # Hosted TupleInstanceType#implements?(TupleInstanceType)' \
  '  # Hosted TupleInstanceType#implements?(TupleInstanceType)' \
  -- check_port_fn typing_port union_relatives
mutate_compiler_source "a proc of a def nobody calls is cleaned up" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    return if @inert_depth > 0\n    if cd = typing_def' \
  $'    return if @inert_depth > 0\n    if cd = @current_def' \
  -- check_port_fn typing_port uncalled_procs
mutate_compiler_source "what a proc of a def nobody calls calls is live" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    enter_instance(typing_def, target_def)' \
  '    enter_instance(old_def, target_def)' \
  -- check_port_fn typing_port uncalled_procs
mutate_compiler_source "@def in a proc is the def around it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return @literal_def if @literal_def && @literal_enclosing' \
  '' \
  -- check_port_fn typing_port proc_def
mutate_compiler_source "an instance variable assigned itself in a proc is no assignment without effect" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return false if (target.is_a?(InstanceVar) || target.is_a?(ClassVar)) && typing_def.nil?' \
  '    return false if (target.is_a?(InstanceVar) || target.is_a?(ClassVar)) && @current_def.nil?' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_proc_self_assign_refused.iyi" --prelude
mutate_compiler_source "an instance variable is declared in a proc" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if typing_def && node.var.is_a?(InstanceVar)' \
  '    if @current_def && node.var.is_a?(InstanceVar)' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_proc_declares_refused.iyi" --prelude
mutate_compiler_source "a variable's written type is no type parameter of its def" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    # A name is a free variable of the def first (hosted lookup_type with free_vars), as lookup_under reads it.\n    free = body_free_types' \
  '    free = nil.as(Hash(String, Type)?)' \
  -- check_port_fn typing_port written_parameters
mutate_compiler_source "a proc of an inherited def reads no type parameter" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    @current_def || @literal_enclosing\n  end' \
  $'    @current_def\n  end' \
  -- check_port_fn typing_port written_parameters
mutate_compiler_source "a named tuple of a free variable is not made" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      if base_type.is_a?(GenericClassType) && base_type.full_name == "NamedTuple"' \
  '      if false' \
  -- check_port_fn typing_port written_parameters
mutate_compiler_source "a module of a free variable is not made" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  $'      if base_type.is_a?(GenericClassType) || base_type.is_a?(GenericModuleType)\n        args = [] of Type' \
  $'      if base_type.is_a?(GenericClassType)\n        args = [] of Type' \
  -- check_port_fn typing_port written_parameters
mutate_compiler_source "a class method reads no parameter of its class in a written type" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      binding = binding.as(MetaclassType).instance_type' \
  '      nil' \
  -- check_port_fn typing_port written_parameters
mutate_compiler_source "a proc type in a task's block is not known" \
  "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    elsif node.is_a?(ProcNotation)' \
  '    elsif node.is_a?(ProcNotation) && false' \
  -- check_port_fn typing_port task_names
mutate_compiler_source "a size in a task's block is not known" \
  "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    elsif node.is_a?(SizeOf) || node.is_a?(AlignOf) ||' \
  '    elsif node.is_a?(AlignOf) ||' \
  -- check_port_fn typing_port task_names
mutate_compiler_source "an offset in a task's block is not known" \
  "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    elsif node.is_a?(OffsetOf)' \
  '    elsif node.is_a?(OffsetOf) && false' \
  -- check_port_fn typing_port task_names
mutate_compiler_source "a responds_to? in a task's block folds no branch" \
  "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  $'    return visitor.cleanup_truth(node)\n' \
  $'    return 2\n' \
  -- check_port_fn typing_port task_names
mutate_compiler_source "a splat in a task's block is not known" \
  "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '    elsif node.is_a?(Splat)' \
  '    elsif node.is_a?(Splat) && false' \
  -- check_port_fn typing_port task_names
mutate_compiler_source "a block in a branch nothing enters is refused beside a closure" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if @dead_depth > 0 && beside_closure?(node)' \
  '    if false' \
  -- check_port_fn typing_port closured_dead
mutate_compiler_source "a captured local a test leaves no type is read as nothing" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '          if odd.nil? && binding.untyped_reads.any? { |entry| binding.bound.has_key?(entry) }' \
  '          if false' \
  -- check_port_fn typing_port closured_dead
mutate_compiler_source "a captured block's reads are the scope's after it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'                @untyped_locals = saved_untyped\n                record_closure_typing(' \
  '                record_closure_typing(' \
  -- check_port_fn typing_port closured_dead
mutate_compiler_source "a typeof's reads are the scope's after it" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    @untyped_locals = saved_untyped\n    result' \
  '    result' \
  -- check_port_fn typing_port closured_dead
mutate_compiler_source "a class below a generic includer is left out of the module's values" \
  "$REPO/src/compiler/types/intersect.iyi" \
  '        add_classes_below_the_generic(mod, inc, all)' \
  '' \
  -- check_port_fn typing_port generic_includer_subclasses
mutate_compiler_source "a generic module written with its arguments leaves out the classes below its includer" \
  "$REPO/src/compiler/types/intersect.iyi" \
  '    return false unless mod.is_a?(ModuleType) || mod.is_a?(GenericModuleInstanceType)' \
  '    return false unless mod.is_a?(ModuleType)' \
  -- check_port_fn typing_port generic_module_includer_subclasses
mutate_compiler_source "an abstract instance of a generic includer is one of the module's values" \
  "$REPO/src/compiler/types/intersect.iyi" \
  '        unless mod.is_a?(ModuleType) && inc.is_a?(GenericClassInstanceType) && inc.abstract? && generic_includes?(inc, mod)' \
  '        unless false' \
  -- check_port_fn typing_port abstract_generic_includer
mutate_compiler_source "the overloads' instances are made after the generic superclasses" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      make_declared_instances(index, @waiting_instances.size)' \
  '' \
  -- check_port_fn typing_port compared_instance_order
mutate_compiler_source "a class declared below a comparison is made an instance there" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return if writes_free?(written, vars) || writes_underscore?(written) || writes_unbound_subclass?(written, owner)' \
  '    return if writes_free?(written, vars) || writes_underscore?(written)' \
  -- check_port_fn typing_port compared_instance_order
# The rows 0.23.0's port answered otherwise than 0.22.0 (compile_silent_rows and the _refused fixtures beside it).
mutate_compiler_source "NoReturn written as a value is a value that never returns" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    elsif @in_type_args == 0 && t.is_a?(NoReturnType)' \
  '    elsif @in_type_args < 0 && t.is_a?(NoReturnType)' \
  -- check_port_fn typing_port silent_rows
mutate_compiler_source "Void written as a value is no class object" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    elsif @in_type_args == 0 && t.is_a?(VoidType)' \
  '    elsif @in_type_args < 0 && t.is_a?(VoidType)' \
  -- check_port_fn typing_port silent_rows
mutate_compiler_source "a class method of Void's class object is not lowered" \
  "$REPO/src/compiler/lower/call.iyi" \
  ' || inst.is_a?(VoidType) ||' \
  ' ||' \
  -- check_port_fn typing_port silent_rows
mutate_compiler_source "the class of a generic module's instance is the generic's before it is made" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '        stand_under_object_class(facts) if facts.is_module == true' \
  '        stand_under_object_class(facts) if false' \
  -- check_port_fn typing_port silent_rows
mutate_compiler_source "an include's argument is made after the generic superclasses" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        entry.node.type_vars.each { |argument| DeclarationOrder.make_argument(argument, entry.owner) }' \
  '' \
  -- check_port_fn typing_port silent_rows
mutate_compiler_source "includes' arguments are made as the includes are resolved, the last first" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    make_declared_instances(2147483647, last)' \
  '' \
  -- check_port_fn typing_port silent_rows
mutate_compiler_source "a default's private name is looked up aloud" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    @program.private_paths_unresolved = true\n    found = lookup_declared?(restriction, scope_self)' \
  '    found = lookup_declared?(restriction, scope_self)' \
  -- check_port_fn typing_port silent_rows
mutate_compiler_source "only a free variable takes a default that never returns, not _" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    return val_type if restriction.is_a?(Underscore)\n' \
  '' \
  -- check_port_fn typing_port silent_rows
mutate_compiler_source "a default that never returns takes no free variable" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'    return val_type if restriction.is_a?(Path) && restriction.names.size == 1 && free.includes?(restriction.names[0])\n' \
  '' \
  -- check_port_fn typing_port silent_rows
mutate_compiler_source "a default that never returns is taken whatever its restriction" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return refuse_raising_default(node, restriction, defining.as(ModuleType), names, val_type) if val_type.is_a?(NoReturnType)' \
  '    return val_type if val_type.is_a?(NoReturnType)' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_raising_default_refused.iyi" --prelude
mutate_compiler_source "a default that never returns meets no private name" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        if CallMatch.private_path_message?(found.message) || found.message.starts_with?("undefined constant ")' \
  '        if false' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_private_raising_default_refused.iyi" --prelude
mutate_compiler_source "a def with a typeof in its signature is not typed" \
  "$REPO/src/compiler/semantic/definition_typing.iyi" \
  '      if typeof_written?(lookup_scope, written)' \
  '      if false' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_typeof_restriction_refused.iyi" --prelude
mutate_compiler_source "a variable written uninitialized holds a root type" \
  "$REPO/src/compiler/semantic/type_nodes.iyi" \
  '  unless node.declared_type.is_a?(Metaclass) || type_node_lookup(visitor).can_be_stored?(named)' \
  '  unless true' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_value_union_refused.iyi" --prelude
mutate_compiler_source "uninitialized self of a bare generic is a variable" \
  "$REPO/src/compiler/semantic/type_nodes.iyi" \
  $'  named = named.generic_type if named.is_a?(GenericClassInstanceType) && TypeQueries.unbound?(named)\n' \
  '' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_value_union_generic_refused.iyi" --prelude
mutate_compiler_source "an instance variable written uninitialized holds a root type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if declared_instance.is_a?(GenericModuleType) || !(node.declared_type.is_a?(Metaclass) || TypeLookup.new(type_node_system(@program).instances).can_be_stored?(declared_instance))' \
  '    if declared_instance.is_a?(GenericModuleType)' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_uninitialized_ivar_refused.iyi" --prelude
mutate_compiler_source "a union a free variable writes holds a root type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        if member_type && !member_type.is_a?(GenericClassType) && !member_type.is_a?(GenericModuleType) && !' \
  '        if false && !' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_free_union_local_refused.iyi" --prelude
mutate_compiler_source "a def written again stays beside the first" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        if same_def_signature?(l[i], a_def)' \
  '        if false && same_def_signature?(l[i], a_def)' \
  -- check_port_fn defs_alike_port
mutate_compiler_source "Union(A, B) of two classes under one is not that one's hierarchy" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        members = merged_classes(members)' \
  '' \
  -- check_port_fn defs_alike_port
mutate_compiler_source "Union(A, B) among type arguments takes the class they share" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    !ArgRestriction.written_union?(argument).nil? || ArgRestriction.reads_written_arguments?(argument)' \
  '    ArgRestriction.reads_written_arguments?(argument)' \
  -- check_port_fn typing_port written_restrictions
mutate_compiler_source "a generic with a _ in it is an instance" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '            unread = writes_free?(generic, first_vars) || writes_underscore?(generic)' \
  '            unread = writes_free?(generic, first_vars)' \
  -- check_port_fn defs_alike_port
mutate_compiler_source "a named tuple with a _ in it names a type" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    (named = node.named_args) ? named.any? { |entry| writes_underscore?(entry.value) } : false' \
  '    false' \
  -- check_port_fn defs_alike_port
mutate_compiler_source "self in a field of a generic class is the bare generic" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return current_type if hook.nil? || !(current_type.is_a?(GenericClassType) || current_type.is_a?(GenericModuleType))' \
  '    return current_type if hook.nil? || true' \
  -- check_port_fn typing_port widened_fields
mutate_compiler_source "what is written alike is compared by the types it names" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      return 1 if r2.is_a?(Self) || !t2.is_a?(TraitType) || !text.includes?("self")' \
  '      return 1 if !text.includes?("self")' \
  -- check_port_fn typing_port abstract_answers
mutate_compiler_source "a parameter restricted by _ answers no abstract def" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return true if restriction.is_a?(Underscore)' \
  '    return false if restriction.is_a?(Underscore)' \
  -- check_port_fn typing_port abstract_answers
mutate_compiler_source "Union(A, B) for an abstract def is a generic of its own" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  ' if base && base.object_id == @program.types["Union"].object_id' \
  ' if false && base && base.object_id == @program.types["Union"].object_id' \
  -- check_port_fn typing_port abstract_answers
mutate_compiler_source "a number a superclass was given is a type in a def" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return number_read(node, t) if t.is_a?(NumberValueType)' \
  '    return number_read(node, t) if false && t.is_a?(NumberValueType)' \
  -- check_port_fn typing_port number_arguments
mutate_compiler_source "a def written again takes the place of the one written alike wherever it stands" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '          if less_strict_before?(l, i, a_def)' \
  '          if false' \
  -- check_port_fn defs_alike_port
mutate_compiler_source "a class is stricter than an instance of the class's own parameter" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        if writes_free?(second, owner.generic_type_vars)' \
  '        if false' \
  -- check_port_fn defs_alike_port
mutate_compiler_source "a class method's Sub(T) is an instance" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  ' || (owner.is_a?(MetaclassType) && writes_free?(generic, owner.generic_type_vars))' \
  '' \
  -- check_port_fn defs_alike_port
mutate_compiler_source "self is stricter than _" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    # Anything but `self`, whose Self#restriction_of?(ASTNode) answers no.
    return !first.is_a?(Self) if second.is_a?(Underscore)
    if first.is_a?(Union)
      first.as(Union).types.each do |member|
        return false unless restriction_of?' \
  '    return true if second.is_a?(Underscore)
    if first.is_a?(Union)
      first.as(Union).types.each do |member|
        return false unless restriction_of?' \
  -- check_port_fn defs_alike_port
mutate_compiler_source "a block's output stays bound to what an earlier pass's block left" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @def_free_types.delete(clone)' \
  '    nil' \
  -- check_port_fn typing_port widened_output
mutate_compiler_source "a block another key's call typed since is taken as it is" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          if instance.object_id == latest.object_id && typed_since?(flow)' \
  '          if false && typed_since?(flow)' \
  -- check_port_fn closure_carried_port
mutate_compiler_source "restrictions are read before a name the call leaves out is missed" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '        return MatchAttempt.none if definition.args[k].default_value.nil?
        k += 1' \
  '        k += 1' \
  -- check_port_fn defs_alike_port
mutate_compiler_source "a cleanup narrows the variable from what it was where the cleanup stands" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '            elsif off = binding.narrowing_cleanup_off(whole)' \
  '            elsif !decided && (off = binding.narrowing_cleanup_off(whole))' \
  -- check_port_fn closure_carried_port
mutate_compiler_source "what a def takes is read by the imports of the def's own file alone" \
  "$REPO/src/compiler/types/lookup.iyi" \
  '      curr = program.headerless_import?(path.names[0]) if curr.nil?' \
  '      nil' \
  -- check_port_fn typing_port restriction_imports
mutate_compiler_source "a class is a restriction of every instance of a generic above it" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        return hosted_restriction_of?(path, second, owner, first_vars, second_vars, RestrictionResolver.new(owner.program))' \
  '        return true' \
  -- check_port_fn defs_alike_port
mutate_compiler_source "a class is no restriction of a module it includes with its own parameters" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      return true if entry.base.object_id == included.object_id && arguments == written' \
  '      nil' \
  -- check_port_fn defs_alike_port
mutate_compiler_source "a class is a restriction of a module it includes, whatever the arguments" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      return true if entry.base.object_id == included.object_id && arguments == written' \
  '      return true if entry.base.object_id == included.object_id' \
  -- check_port_fn defs_alike_port
mutate_compiler_source "a module a class's parent includes is not the class's" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    !parent.nil? && !node.nil? && includes_through?(' \
  '    !parent.nil? && parent.object_id == mod.object_id && !node.nil? && includes_through?(' \
  -- check_port_fn defs_alike_port
mutate_compiler_source "a module's own includes are not looked at" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      return true if includes_through?(entry.base, arguments, included, written)' \
  '      nil' \
  -- check_port_fn defs_alike_port
mutate_compiler_source "a cleanup closed before the variable is written again is refused" \
  "$REPO/src/compiler/semantic/closures.iyi" \
  '            if !decided || binding.bound_odd_read?(whole)' \
  '            if !decided || binding.cleanup_reads.size > 0 || binding.bound_odd_read?(whole)' \
  -- check_port_fn closure_carried_port
mutate_compiler_source "a required file that imports has its uncalled defs typed" \
  "$REPO/src/compiler/compiler.iyi" \
  '      mod_info.user_imports.each { |file| user_files.add(normalize_path(file)) }' \
  '      user_files.add(normalize_path(mod_info.filename)) unless mod_info.user_imports.empty?
      mod_info.user_imports.each { |file| user_files.add(normalize_path(file)) }' \
  -- check_port_fn typing_port required_imports
mutate_compiler_source "self in a def super reaches is the receiver" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    arms = lookup_call_arms(lookup_in, lookup_in, name, node.args, node, walk, false, false)' \
  '    arms = lookup_call_arms(lookup_in, scope.as(Type), name, node.args, node, walk, false, false)' \
  -- check_port_fn typing_port super_order
mutate_compiler_source "self in a def with a default argument is the receiver" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      found = lookup_call_arms(lookup_owner, lookup_owner, node.name' \
  '      found = lookup_call_arms(lookup_owner, rec_type, node.name' \
  -- check_port_fn typing_port super_order
mutate_compiler_source "a default argument's dispatch is typed for the class that wrote the def" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    if node.super? || (node.expansion && node.obj.nil?)' \
  '    if node.super?' \
  -- check_port_fn typing_port super_order
mutate_compiler_source "a union's metaclass is no restriction" \
  "$REPO/src/compiler/types/lookup.iyi" \
  '    elsif base_type.is_a?(UnionType)' \
  '    elsif base_type.is_a?(UnionType) && false' \
  -- check_port_fn typing_port union_metaclass_restriction
mutate_compiler_source "a splat target's value is checked in a branch nothing enters" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        cleanup_refuse(value, splat_target_rule' \
  '        return refuse(value, splat_target_rule' \
  -- check_port_fn typing_port narrowed_values
mutate_compiler_source "a macro's call in a branch nothing enters is not known" \
  "$REPO/src/compiler/semantic/spawn_placement.iyi" \
  '        if @untransformed
          walk_call(node.as(Call))' \
  '        if @untransformed
          unavailable("a macro call")' \
  -- check_port_fn typing_port task_names
mutate_compiler_source "an alias of a proc type is no instance of Proc" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      return ResolvedRestriction.instance(@program.proc_type, members)' \
  '      return nil' \
  -- check_port_fn typing_port alias_overloads
mutate_compiler_source "a free name of a union inside a generic takes one member" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  $'    if arg_type.is_a?(UnionType)\n      FreeBindings.bind_union_members' \
  $'    if false && arg_type.is_a?(UnionType)\n      FreeBindings.bind_union_members' \
  -- check_port_fn typing_port alias_overloads
mutate_compiler_source "a free name beside a class's own type parameter or self takes what they take" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  'alternative, member, owner, free, bound, self_type).type.nil? }' \
  'alternative, member, nil, free, bound, nil).type.nil? }' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "the variables of a call are bound again from the types its match made" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '          narrowed = true if answered.as(Type) != arg_type' \
  '          nil' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "an alternative written as a generic binds from an instance of it alone" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '      met = ArgRestriction.restrict_argument(system, home, alternative, arg_type, owner, all_free, bound, self_type)' \
  $'      next if alternative.is_a?(Generic) && !arg_type.is_a?(GenericInstanceType)\n      met = ArgRestriction.restrict_argument(system, home, alternative, arg_type, owner, all_free, bound, self_type)' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "a recursive alias among type arguments is the union T? makes of it" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '        return RestrictResult.no_match if node.type_vars[i].is_a?(Union)' \
  '        nil' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "the metaclass of a union against an arrow is refused" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    return RestrictResult.no_match if node.is_a?(Generic) || node.is_a?(ProcNotation)' \
  '    return RestrictResult.no_match if node.is_a?(Generic)' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "a number is no restriction of the constant that names it" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return names_number?(second, first, owner) if first.is_a?(NumberLiteral) && second.is_a?(Path)
    if first.is_a?(Generic)' \
  '    if first.is_a?(Generic)' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "a constant is no restriction of the number it names" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      return !first_free && second.is_a?(NumberLiteral) && names_number?(path, second, owner)' \
  '      return false' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "a constant is a type argument of its own beside its number" \
  "$REPO/src/compiler/types/type_system.iyi" \
  '(t.is_a?(Const) ? lookup.constant_argument(t) : TypeQueries.virtual_type(t))' \
  'TypeQueries.virtual_type(t)' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "a restriction written with a computed constant takes its number" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    type.is_a?(Const) && !type.value.is_a?(NumberLiteral)' \
  '    false' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "a restriction with a computed constant and no free name is met by the type it names" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    return false unless ArgRestriction.holds_number?(allowed)' \
  '    return false' \
  -- check_port_fn typing_port rare_restrictions
mutate_compiler_source "an operator of a lib's typedef has no code" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  ' if t1.is_a?(TypeDefType) || t2.is_a?(TypeDefType)' \
  ' if false' \
  -- check_port_fn typing_port rare_restrictions
# A generic restriction with no splat against a splat generic's instance takes its leading arguments.
mutate_compiler_source "a splat generic's instance is restricted only by as many arguments as it has" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    if node.type_vars.any? { |tv| tv.is_a?(Splat) } || ArgRestriction.splat_instance?(ts, inst)' \
  '    if node.type_vars.any? { |tv| tv.is_a?(Splat) }' \
  -- check_port_fn typing_port splat_restriction
# A union keeps its parentheses in the name of a splat generic's instance, among the arguments its `*T` holds.
mutate_compiler_source "a splat generic's instance is named with no parentheses around a union it holds" \
  "$REPO/src/compiler/types/types.iyi" \
  '      spread = names.size >= splat && names.size <= last' \
  '      spread = false' \
  -- check_port_fn typing_port splat_union_names
mutate_compiler_source "a macro writes a splat generic with no parentheses around a union it holds" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      args << type_arg_text(tv, base, args.size >= first && args.size <= last)' \
  '      args << type_arg_text(tv, base)' \
  -- check_port_fn typing_port splat_union_names
# A comparison that reaches an alias, or a restriction written with names, is hosted's own, on the types they name.
mutate_compiler_source "a restriction that reaches an alias is compared as the plain types it writes" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'      return path_lookup(path, owner).is_a?(AliasType)\n' \
  $'      return false\n' \
  -- check_port_fn typing_port alias_argument_again
mutate_compiler_source "a restriction written with names is compared by what it writes" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'      return true if generic.named_args || looked_up_restriction?(name, owner, vars)\n' \
  $'      return true if looked_up_restriction?(name, owner, vars)\n' \
  -- check_port_fn typing_port alias_argument_again
mutate_compiler_source "a class is a restriction of an alias of it beside a hierarchy of it" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'    implements?(a.with_virtual(false), b.with_virtual(false))\n  end\n' \
  $'    restriction_of?(a, b)\n  end\n' \
  -- check_port_fn typing_port alias_argument_again
mutate_compiler_source "a union implements nothing its members do" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'    return a.args.all? { |member| implements?(member, b) } if a.members?\n' \
  '' \
  -- check_port_fn typing_port alias_argument_again
mutate_compiler_source "an alias is read before the other restriction is known to name a type" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'        return true if named.nil?\n' \
  $'        return true if named.nil? && !resolver.path(path, owner).nil?\n' \
  -- check_port_fn typing_port alias_argument_again
mutate_compiler_source "two overloads whose NamedTuple restrictions differ are both kept" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'          return true if first_type.nil? || second_type.nil?\n' \
  $'          return true\n' \
  -- check_port_fn typing_port alias_argument_again
mutate_compiler_source "NamedTuple restrictions are ordered by their members" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'          return false if at.nil? || !implements?(a.args[i], b.args[at])\n' \
  $'          return false if at.nil?\n' \
  -- check_port_fn typing_port alias_argument_again
mutate_compiler_source "NamedTuple restrictions are compared member by member under the same key" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'          at = others.index(name)\n' \
  $'          at = i\n' \
  -- check_port_fn typing_port alias_argument_again
mutate_compiler_source "a generic owner's type variable written in a NamedTuple restriction is a type of its own" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'            return nil unless roots && RestrictionResolver.generic_type?(scope)\n' \
  $'            return nil\n' \
  -- check_port_fn typing_port alias_argument_again
mutate_compiler_source "restrictions written alike are looked up" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'    return true if first.is_a?(Generic) && second.is_a?(Generic) && first == second && first_vars == second_vars\n' \
  '' \
  -- check_port_fn typing_port alias_argument_again
mutate_compiler_source "an instance of a hierarchy is no restriction of an alias of its generic" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return false if a.plain? && b.plain? && !b.virtual && a.base == b.base' \
  '    return false if b.plain? && !b.virtual && a.base == b.base' \
  -- check_port_fn typing_port alias_argument_again
mutate_compiler_source "a union an alias names takes a member that cannot be stored" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'        refuse_unstored(resolved, "in unions")\n' \
  '' \
  -- check_port_fn alias_unstored_port
mutate_compiler_source "a union written among the overloads takes a type argument that cannot be stored" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'      refuse_unstored(resolved, "as a generic type argument") if ["Union", "Pointer", "StaticArray", "Tuple", "Proc"].includes?(generic_type.full_name)\n' \
  '' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_unstored_union_argument_refused.iyi" --prelude
mutate_compiler_source "a generic of the program is refused an unbound one as its argument" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  ' if ["Union", "Pointer", "StaticArray", "Tuple", "Proc"].includes?(generic_type.full_name)' \
  '' \
  -- check_port_fn typing_port alias_argument_again
mutate_compiler_source "comparisons made again refuse what hosted could not name" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'    return nil if @program.making_compared?\n' \
  '' \
  -- check_port_fn typing_port alias_argument_again
mutate_compiler_source "self in a def of the program is an error" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  $'    return RestrictResult.no_match if node.is_a?(Self) && (owner.nil? || owner.is_a?(SemanticProgram)) && self_type.nil?\n' \
  '' \
  -- check_port_fn typing_port alias_overloads
mutate_compiler_source "a loop inside a loop keeps a type it does not write" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  ' if scan.macros || scan.all || scan.written?(name)' \
  '' \
  -- check_port_fn typing_port loop_entries
mutate_compiler_source "a metaclass restriction compares the metaclasses" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  $'    if written.is_a?(Metaclass)\n' \
  $'    if false\n' \
  -- check_port_fn typing_port union_metaclass_restriction
mutate_compiler_source "a value that may be a union's class object binds no T.class" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  'arg_type.union_types.any? { |member| member.is_a?(UnionMetaclassType) }' \
  'arg_type.union_types.any? { |member| member.is_a?(UnionMetaclassType) && false }' \
  -- check_port_fn typing_port union_metaclass_restriction
mutate_compiler_source "a union's metaclass is no self" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  $'    if node.is_a?(Path) || node.is_a?(Self)\n      if' \
  $'    if node.is_a?(Path)\n      if' \
  -- check_port_fn typing_port union_metaclass_restriction
mutate_compiler_source "a union's metaclass written through an alias is not compared" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  'if inner.instance? || inner.members?' \
  'if inner.instance?' \
  -- check_port_fn typing_port union_metaclass_restriction
mutate_compiler_source "a generic of no listed kind asks an alias's arguments" \
  "$REPO/src/compiler/types/lookup.iyi" \
  '    free_form = program.reading_alias_value && !argument_checked?(base_type)' \
  '    free_form = false' \
  -- check_port_fn typing_port alias_overloads
mutate_compiler_source "a generic module of an instance no value is of has no layout" \
  "$REPO/src/compiler/lower/typer.iyi" \
  '    return @table.int1 if type.is_a?(GenericModuleType)' \
  '' \
  -- check_port_fn typing_port alias_overloads
mutate_compiler_source "an output with a wildcard inside is looked up" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return false unless writes_underscore?(output)' \
  '    return false unless output.is_a?(Underscore)' \
  -- check_port_fn typing_port block_notation
mutate_compiler_source "a metaclass among alternatives is looked up" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  $'    if node.is_a?(Metaclass)\n      return ArgRestriction.restrict_metaclass(ts, scope, node.as(Metaclass), arg_type, owner, free, bound, self_type)\n    end\n    if node.is_a?(Generic) && FreeBindings.mentions?(node, free)' \
  '    if node.is_a?(Generic) && FreeBindings.mentions?(node, free)' \
  -- check_port_fn typing_port union_metaclass_restriction
mutate_compiler_source "an alias of a metaclass is the class's alone" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      elsif @value.is_a?(Metaclass) && (hook = @program.merge_hook)' \
  '      elsif false && (hook = @program.merge_hook)' \
  -- check_port_fn typing_port union_metaclass_restriction
mutate_compiler_source "a restriction on a generic class nothing made makes none" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  $'    ts.instances.unmade_met += 1\n    true\n' \
  $'    false\n' \
  -- check_port_fn typing_port unmade_generic
mutate_compiler_source "an instance nothing made is met by the walk of the argument" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  $'      concrete = ArgRestriction.unwrap_alias(ts, arg_type)\n' \
  $'      return RestrictResult.no_match if unmade\n      concrete = ArgRestriction.unwrap_alias(ts, arg_type)\n' \
  -- check_port_fn typing_port unmade_instances
mutate_compiler_source "comparing overloads makes the instances it looks up" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '        @program.compare_generics(self, a_def)' \
  '        nil' \
  -- check_port_fn typing_port unmade_instances
mutate_compiler_source "an instance made after a call gives it no missed arm" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    instances.made_until = @unmade_calls[node.object_id]? || 2147483647' \
  '    instances.made_until = 2147483647' \
  -- check_port_fn typing_port unmade_instances
mutate_compiler_source "a free name is bound by the instance what is written out fits" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  $'        return false if taken.nil?\n        next if taken.flow_name == given.flow_name' \
  $'        next if taken.nil?\n        next if taken.flow_name == given.flow_name' \
  -- check_port_fn typing_port unmade_instances
mutate_compiler_source "an alias of a class replaces one of its subclasses" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return compare(a, b) unless a.virtual && !b.members? && !cycle_pair?(a, b)' \
  '    return compare(a, b)' \
  -- check_port_fn typing_port alias_overloads
mutate_compiler_source "a module is taken in part by an alias of a union" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    allowed.union_types.any? { |member| !ArgRestriction.restrict_type(ts, arg, member).nil? } ? arg : nil' \
  '    ts.restrict(arg, allowed)' \
  -- check_port_fn typing_port alias_overloads
mutate_compiler_source "a module meets a generic by its own parents only" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  $'    return RestrictResult.no_match if arg_type.is_a?(GenericInstanceType) || !TypeIntersect.module_like?(arg_type)\n' \
  $'    return RestrictResult.no_match\n' \
  -- check_port_fn typing_port module_generics
mutate_compiler_source "a module's first includer binds a free variable" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    included = TypeIntersect.including_union(ts.program, arg_type)' \
  '    included = TypeIntersect.direct_includers(arg_type).first?' \
  -- check_port_fn typing_port module_generics
mutate_compiler_source "an instance of a generic module is one of a class that includes it" \
  "$REPO/src/compiler/semantic/restrictions.iyi" \
  '    arg.is_a?(VirtualType) || TypeIntersect.module_like?(arg)' \
  '    arg.is_a?(VirtualType) || TypeIntersect.module_like?(arg) && !arg.is_a?(GenericModuleInstanceType)' \
  -- check_port_fn typing_port module_generics
mutate_compiler_source "a class is stricter than a generic of _" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  ' || writes_underscore?(second)' \
  '
        return true if writes_underscore?(second)' \
  -- check_port_fn typing_port module_generics
mutate_compiler_source "a break of the loop binds nothing to itself" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      @all = true if @blocks == 0 && (@own.is_a?(While) || @own.is_a?(Until))' \
  '      nil' \
  -- check_port_fn typing_port loop_entries
mutate_compiler_source "a loop inside a loop leaves the variables the same" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      @all = true unless node.object_id == @own.object_id' \
  '      nil' \
  -- check_port_fn typing_port loop_entries
mutate_compiler_source "an if with a branch that ends leaves the variable it tests the same" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'  private def ends?(branch : ASTNode) : Bool\n    @visitor.type_of?(branch).is_a?(NoReturnType)' \
  $'  private def ends?(branch : ASTNode) : Bool\n    false' \
  -- check_port_fn typing_port loop_entries
mutate_compiler_source "a super looks for an initialize in the superclass's modules" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    walk = name == "initialize" ? ArmWalk::Own : ArmWalk::Parents' \
  '    walk = name == "initialize" ? ArmWalk::Modules : ArmWalk::Parents' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_super_initialize_refused.iyi" --prelude
mutate_compiler_source "defs that take some of an argument's types keep a call from casting its numbers" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      return shared if shared.error || shared.cover_all?' \
  '      return shared if shared.error || !shared.empty?' \
  -- check_port_fn typing_port partial_casts
mutate_compiler_source "a parameter of a recursive alias takes no number that is to be cast" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '    allowed = TypeMerge.remove_alias(allowed) if allowed.is_a?(AliasType)' \
  '' \
  -- check_port_fn typing_port partial_casts
mutate_compiler_source "defs around the class that take some of an argument's types keep a call from casting its numbers" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  $'      return around if around.error || around.cover_all?\n      found' \
  $'      return around if around.error || !around.empty?\n      found' \
  -- check_port_fn typing_port partial_casts
mutate_compiler_source "a number the class's defs and the file's take as different types is cast for the file's" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        if error = arm_cast_ambiguity(own + outer, args, named_nodes)' \
  '        if error = nil.as(String?)' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_ambiguous_scope_refused.iyi" --prelude
mutate_compiler_source "a call that splats a value is asked for an ambiguous cast" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    signature.splatted = @written_args.has_key?(call_node.object_id)' \
  '' \
  -- check_port_fn typing_port partial_casts
mutate_compiler_source "the forwarding call of a default value must run what a subclass overrides" \
  "$REPO/src/compiler/lower/call.iyi" \
  '  return if node.expansion && node.obj.nil?' \
  '' \
  -- check_port_fn typing_port partial_casts
mutate_compiler_source "a class method a generic's instance hands down takes no default value" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      if owner.is_a?(MetaclassType) && lookup_owner.is_a?(GenericClassInstanceType)' \
  '      if false && lookup_owner.is_a?(GenericClassInstanceType)' \
  -- check_port_fn typing_port super_order
mutate_compiler_source "a declared class variable forgets the members its reads were given" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      widen_field(mv) if mv.read' \
  '' \
  -- check_port_fn typing_port proc_results
mutate_compiler_source "a required file's imports are not reached by the file that requires it" \
  "$REPO/src/compiler/compiler.iyi" \
  '    Compiler.share_required_edges(prog, resolved)' \
  '' \
  -- check_port_fn typing_port required_imports
mutate_compiler_source "a name another file imported is every file's" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      return nil if shared.nil? || shared.object_id != found.object_id' \
  '      return nil' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_required_import_refused.iyi" --prelude
mutate_compiler_source "the elements of a restricted splat bind no free variable" \
  "$REPO/src/compiler/semantic/match.iyi" \
  '          if walked || FreeBindings.mentions?(splat_restriction.as(ASTNode), match_free)' \
  '          if walked || false && FreeBindings.mentions?(splat_restriction.as(ASTNode), match_free)' \
  -- check_port_fn typing_port written_restrictions
mutate_compiler_source "a pass thrown away takes back the writes of an instance it keeps" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @settle_undo.truncate(0, undo_mark) if block.nil? && @settle_undo.size > undo_mark' \
  '    nil' \
  -- check_port_fn typing_port declared_passes
mutate_compiler_source "a modifier before a top-level call is dropped" \
  "$REPO/src/compiler/compiler.iyi" \
  '      top_level << node # refused where it is typed, unless the call is a macro'"'"'s' \
  '      top_level << node.exp' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_call_modifier_refused.iyi" --prelude
mutate_compiler_source "an abstract class with no def for a call is a target the call misses" \
  "$REPO/src/compiler/lower/call.iyi" \
  '    next if concrete.abstract? && !abstract_class_answers?(low, node, concrete)' \
  '    nil' \
  -- check_port_fn typing_port abstract_class_value
mutate_compiler_source "a call its own level covers goes on to the parents" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'if covered || (walk == ArmWalk::Modules' \
  'if (walk == ArmWalk::Modules' \
  -- check_port_fn typing_port literal_overloads
mutate_compiler_source "a splat's elements bind a free name by their own types, cast or not" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        if arg_type = (given ? given[index]? : nil) || child_type(arg)' \
  '        if arg_type = child_type(arg)' \
  -- check_port_fn typing_port written_restrictions
mutate_compiler_source "a named argument's free name takes the place of the splat's" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '          known.each { |name, type| free_types[name] = type unless free_types.has_key?(name) }' \
  '          nil' \
  -- check_port_fn typing_port written_restrictions
mutate_compiler_source "an abstract class nothing inherits from is no value of its parent's metaclass" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '      next if !metaclass && subtype.abstract? && TypeQueries.subclasses(subtype).empty?' \
  '      next if subtype.abstract? && TypeQueries.subclasses(subtype).empty?' \
  -- check_port_fn typing_port abstract_class_value
mutate_compiler_source "a class body's value for an instance variable runs as the class allocated" \
  "$REPO/src/compiler/lower/primitives.iyi" \
  '      owner : Type = type.is_a?(GenericClassInstanceType) ? type.as(GenericClassInstanceType).metaclass : type' \
  '      owner : Type = real.is_a?(GenericClassInstanceType) ? real.as(GenericClassInstanceType).metaclass : real' \
  -- check_port_fn typing_port initializer_scope
mutate_compiler_source "a dispatch over constructors reads the bare generic as its receiver" \
  "$REPO/src/compiler/lower/call.iyi" \
  '    runtime_type = low.analysed.call_receiver?(node) || TypeIndirection' \
  '    runtime_type = TypeIndirection' \
  -- check_port_fn typing_port literal_overloads
mutate_compiler_source "a proc of an instance method that reads no self reads no class variable" \
  "$REPO/src/compiler/lower/proc.iyi" \
  '  if class_owner.nil? && carried.nil? && !frame.is_a?(SemanticProgram)' \
  '  if false && class_owner.nil? && carried.nil? && !frame.is_a?(SemanticProgram)' \
  -- check_port_fn typing_port proc_results
mutate_compiler_source "an enum's class variables are not guessed" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    if node.members.any? { |member| !member.is_a?(Arg) }' \
  '    if false' \
  -- check_port_fn typing_port literal_overloads
mutate_compiler_source "super in an enum's method is refused" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  ' || owner.is_a?(EnumType)
      walk_scope = false' \
  '
      walk_scope = false' \
  -- check_port_fn typing_port literal_overloads
mutate_compiler_source "a block parameter's alias is no notation" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    return nil unless named.is_a?(ProcInstanceType)
    proc_type' \
  '    return nil unless false && named.is_a?(ProcInstanceType)
    proc_type' \
  -- check_port_fn typing_port block_notation
mutate_compiler_source "a class method of a written instance is read with no instance" \
  "$REPO/src/compiler/semantic/instance_vars.iyi" \
  '      @type_override_instance = holder.as(GenericClassInstanceType)' \
  '      @type_override_instance = nil' \
  -- check_port_fn typing_port block_notation
mutate_compiler_source "a new on a class value asks no module for its initialize" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'found.empty? && !own_initializers(subtype).empty?' \
  'found.empty? && false' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_module_initialize_refused.iyi" --prelude
mutate_compiler_source "a root type is a variable's type" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    unless node.declared_type.is_a?(Metaclass) || named.is_a?(GenericClassType) || TypeLookup' \
  '    unless true || TypeLookup' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_root_variable_refused.iyi" --prelude
mutate_compiler_source "a splat's member is cast as a literal" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '(@splat_elements.includes?(arg.object_id) ? Splat.new(arg) : arg)' \
  'arg' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_splat_literal_refused.iyi" --prelude
mutate_compiler_source "self in a generic module's def is the module" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '        self_restriction = TypeQueries.instance_type(owner) if self_restriction.nil?' \
  '        self_restriction = nil if self_restriction.nil?' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_module_self_refused.iyi" --prelude

# The methods of macro code's nodes, each by a line its fixture reads.
mutate_compiler_source "a parenthesized expression ends where its last one does" \
  "$REPO/src/compiler/syntax/parser.iyi" \
  '    node = Expressions.new(exps).at(location).at_end(end_location)' \
  '    node = Expressions.new(exps).at(location)' \
  -- check_port_fn macro_node_fields_port
mutate_compiler_source "a tuple literal has no end" \
  "$REPO/src/compiler/syntax/parser.iyi" \
  '    TupleLiteral.new(exps).at(location).at_end(end_location)' \
  '    TupleLiteral.new(exps).at(location)' \
  -- check_port_fn macro_node_fields_port
mutate_compiler_source "a macro array's uniq keeps every element" \
  "$REPO/src/compiler/macros/collections.iyi" \
  '      elements.each { |element| found << element unless includes?(found, element) }' \
  '      elements.each { |element| found << element }' \
  -- check_port_fn macro_collections_port
mutate_compiler_source "a string a macro writes with escapes keeps what the first escape spells" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  '    builder << first' \
  '    builder << ""' \
  -- check_port_fn written_literals_port
mutate_compiler_source "a based integer literal is converted with every digit" \
  "$REPO/src/compiler/syntax/lexer.iyi" \
  '        small = small * base.to_u64 + digit' \
  '        small = small * (base == 8 ? 10_u64 : base.to_u64) + digit' \
  -- check_port_fn written_literals_port
mutate_compiler_source "a variable the hints name is asked for by its name" \
  "$REPO/src/compiler/semantic/closured_hints.iyi" \
  '    @names.has_key?(name)' \
  '    false' \
  -- check_port_fn written_literals_port
mutate_compiler_source "a macro array's reduce starts from its first element whatever it is given" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '    if memo.nil?
' \
  '    if true
' \
  -- check_port_fn macro_collections_port
mutate_compiler_source "a macro's operator assignment assigns nothing" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      return evaluate(Normalizer.new(@temp_names || NormalizerProgram.new).normalize(node))' \
  '      return node' \
  -- check_port_fn macro_collections_port
mutate_compiler_source "a macro's assignment of several variables assigns none" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      return evaluate(LiteralExpander.new(@temp_names || NormalizerProgram.new).expand_multi_assign(node.as(MultiAssign)))' \
  '      return node' \
  -- check_port_fn macro_collections_port
mutate_compiler_source "a macro array's open range ends before its last element" \
  "$REPO/src/compiler/macros/collections.iyi" \
  '    stop -= 1 if from.exclusive && !last.nil?' \
  '    stop -= 1 if from.exclusive || last.nil?' \
  -- check_port_fn macro_collections_port
mutate_compiler_source "a macro hash's key equals an identifier of its text" \
  "$REPO/src/compiler/macros/collections.iyi" \
  '    return false if a.is_a?(MacroId) || b.is_a?(MacroId)' \
  '    return MacroStrings.macro_id(a) == MacroStrings.macro_id(b) if a.is_a?(MacroId) || b.is_a?(MacroId)' \
  -- check_port_fn macro_collections_port
mutate_compiler_source "a macro's regular expression ignores /i" \
  "$REPO/src/compiler/macros/strings.iyi" \
  'MacroRx.compile(source.value, literal.options.includes?(RegexOptions::IGNORE_CASE))' \
  'MacroRx.compile(source.value, false)' \
  -- check_port_fn macro_strings_port
mutate_compiler_source "a macro's match leaves out the named groups" \
  "$REPO/src/compiler/macros/strings.iyi" \
  '      entries << HashLiteral::Entry.new(StringLiteral.new(name), group_text(match[match.group_numbers[i]]?))' \
  '      name.bytesize + i' \
  -- check_port_fn macro_strings_port
mutate_compiler_source "a macro's upcase decodes a byte that begins no character" \
  "$REPO/src/compiler/macros/strings.iyi" \
  '      return StringLiteral.new(cased_bytes(text, true, true, false)) if text.size == text.bytesize' \
  '      # decoded' \
  -- check_port_fn macro_strings_port
mutate_compiler_source "a piece of a macro's string is cut by characters that all have a byte of their own" \
  "$REPO/src/compiler/macros/strings.iyi" \
  '      width = char.bytesize' \
  '      width = 1' \
  -- check_port_fn macro_strings_port
mutate_compiler_source "a macro string's to_i is in base ten whatever it is given" \
  "$REPO/src/compiler/macros/strings.iyi" \
  '    value = text.strip.to_i64?(radix)' \
  '    value = text.strip.to_i64?(10)' \
  -- check_port_fn macro_strings_port
mutate_compiler_source "a call a macro reads with no receiver has a nil one" \
  "$REPO/src/compiler/macros/nodes.iyi" \
  '    when "receiver"  then or_nop(node.obj)' \
  '    when "receiver"  then or_nil(node.obj)' \
  -- check_port_fn macro_node_fields_port
mutate_compiler_source "a call a macro reads has no named arguments" \
  "$REPO/src/compiler/macros/nodes.iyi" \
  '      named = node.named_args
      named ? list(named) : Nop.new' \
  '      ArrayLiteral.new([] of ASTNode)' \
  -- check_port_fn macro_node_fields_port
# The numbers of macro code (macros/numbers.iyi), each rule by the line of compile_macro_numbers it changes.
mutate_compiler_source "a macro's / of two integers is an integer" \
  "$REPO/src/compiler/macros/numbers.iyi" \
  '    return quotient_of(number, right) if method == "/"' \
  '    return integer(number, right, "//") if method == "/"' \
  -- check_port_fn macro_numbers_port
mutate_compiler_source "a macro's float beside an integer is computed as an integer" \
  "$REPO/src/compiler/macros/numbers.iyi" \
  '    if float?(number.kind) || float?(right.kind)' \
  '    if float?(right.kind)' \
  -- check_port_fn macro_numbers_port
mutate_compiler_source "a macro's number literals of two kinds are equal by their text" \
  "$REPO/src/compiler/macros/collections.iyi" \
  '    a == b
' \
  '    return a.value == b.value if a.is_a?(NumberLiteral) && b.is_a?(NumberLiteral)
    a == b
' \
  -- check_port_fn macro_numbers_port
mutate_compiler_source "a macro's single beside a double is compared as a single" \
  "$REPO/src/compiler/macros/numbers.iyi" \
  '    left.kind == NumberKind::F64 || right.kind == NumberKind::F64 ? NumberKind::F64 : NumberKind::F32' \
  '    left.kind == NumberKind::F64 && right.kind == NumberKind::F64 ? NumberKind::F64 : NumberKind::F32' \
  -- check_port_fn macro_numbers_port
[ "$HOST_OS" = windows ] || mutate_compiler_source "a macro's whole power of a double is the correctly rounded one" \
  "$REPO/src/compiler/macros/numbers.iyi" \
  '    squared = right.kind == NumberKind::I32' \
  '    squared = false' \
  -- check_port_fn macro_numbers_port
mutate_compiler_source "a macro's remainder by zero is answered" \
  "$REPO/src/compiler/macros/numbers.iyi" \
  '    return result.as(MathError).message if result.is_a?(MathError)' \
  '    return NumberLiteral.new("0", NumberKind::I32) if result.is_a?(MathError)' \
  -- check_refusal_rebuilt "$REPO/bench/fixtures/compile_macro_number_zero_refused.iyi" --prelude
mutate_compiler_source "a def on self of a file's top level is a method of the program's class" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  'target_type = @current_type.is_a?(SemanticProgram) ? @current_type : @current_type.metaclass' \
  'target_type = @current_type.metaclass' \
  -- check_port_fn top_self_port
mutate_compiler_source "what a type's body imports is found after the file's own" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return nil if type.is_a?(SemanticProgram) || type.iyi_unit
    tables' \
  '    return nil if type.is_a?(ModuleType)
    tables' \
  -- check_port_fn import_in_body_port
mutate_compiler_source "a group whose block holds macro code is typed by the spawns written beside it" \
  "$REPO/src/compiler/semantic/normalizer.iyi" \
  '      @found = true
      false
    end' \
  '      false
    end' \
  -- check_port_fn typing_port group_shapes
mutate_compiler_source "a task whose own group names its parameter alike uses the outer group" \
  "$REPO/src/compiler/semantic/normalizer.iyi" \
  '      node.args.none? { |arg| arg.name == @name }' \
  '      true' \
  -- check_port_fn typing_port group_shapes
mutate_compiler_source "a for in a macro's text stands where it is written" \
  "$REPO/src/compiler/syntax/parser.iyi" \
  '      return MacroFor.new(vars, exp, body).at_end(token_end_location)' \
  '      return MacroFor.new(vars, exp, body).at(location).at_end(token_end_location)' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "a def of a type's parent overrides the parent's own" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '      return true if implemented == false' \
  '      return true' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "a type's class variables leave out the ones it inherits" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    type.parents.each { |parent| collect_class_vars(parent, found) }' \
  '    nil' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "a macro's for in a program's code stands nowhere" \
  "$REPO/src/compiler/syntax/parser.iyi" \
  '      macro_control.at(location)' \
  '      macro_control' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "the parameter after a macro's splat takes the last argument" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      while i < call.args.size' \
  '      while i < call.args.size - (a_macro.args.size - splat_index - 1)' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "a macro's yield drops the values it gives" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '        given[block.args[i].name] = evaluate(exp) if i < block.args.size' \
  '        evaluate(exp)' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "the loader refuses a macro call that reads a local" \
  "$REPO/src/compiler/loader.iyi" \
  '    parsed = group do |g|
      task = g.spawn { written_parser.parse }
      task.value
    end
    Loader.collect_import_paths(parsed, written, @macro_engine, filename, user_imports, [] of String, !scope.nil?, scope, unaided) unless parsed.is_a?(Panicked)' \
  '    parsed = written_parser.parse
    Loader.collect_import_paths(parsed, written, @macro_engine, filename, user_imports, [] of String, !scope.nil?, scope, unaided)' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "a macro's text knows no local that has no type where it is called" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  '    @untyped_locals.each_key { |name| names << name unless @vars.has_key?(name) }' \
  '' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "the loader's run of a macro appends to the program's own lists" \
  "$REPO/src/compiler/loader.iyi" \
  '    report = @macro_engine.report(a_macro, call.clone.as(Call))' \
  '    report = @macro_engine.report(a_macro, call)' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "resolve? knows no generic of the program" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      return false unless resolves?(node.name) && node.type_vars.all? { |written| resolves?(written) }' \
  '      return false unless MacroAnswers.builtin_type?(node.name.to_s) && node.type_vars.all? { |written| resolves?(written) }' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "resolve? takes a generic with too many arguments" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      return false if wrong_argument_count(node)' \
  '' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "a def a macro writes out again loses the block it never reads" \
  "$REPO/src/compiler/semantic/normalizer.iyi" \
  '      elsif block_arg_restriction.nil?
        res.block_arg = nil
        res.macro_yields = true
        res.yields = true' \
  '      elsif block_arg_restriction.nil?
        res.block_arg = nil
        res.macro_yields = true' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "the size of a static array is a type to a macro" \
  "$REPO/src/compiler/macros/methods.iyi" \
  '    return NumberLiteral.new(shape.name) if first == 45_u8 || (first >= 48_u8 && first <= 57_u8)' \
  '    return NumberLiteral.new(shape.name) if first == 45_u8' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "a named tuple holds no type parameter" \
  "$REPO/src/compiler/semantic/macro_bindings.iyi" \
  '      members = [type.as(Type)]' \
  '      members = [] of Type' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "the name of a setter is cut by characters" \
  "$REPO/src/compiler/syntax/ast.iyi" \
  '      sb << @name[0, @name.bytesize - 1]' \
  '      sb << @name[0, @name.size - 1]' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "the member an exhaustive case names is cut by characters" \
  "$REPO/src/compiler/semantic/main_visitor.iyi" \
  'of_member_name(call.name[0, call.name.bytesize - 1])' \
  'of_member_name(call.name[0, call.name.size - 1])' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "gsub with a block counts characters where the text counts bytes" \
  "$REPO/src/compiler/macros/rx.iyi" \
  '      built << RxText.slice(subject, pos, from) << yield(m)' \
  '      built << RxText.slice(subject, pos, subject[0, from].size) << yield(m)' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "a symbol answers a doc comment and a place of its own" \
  "$REPO/src/compiler/macros/methods.iyi" \
  '      return forwarded(flags, rec, method, args, named_args, block) if rec.is_a?(MacroId) || rec.is_a?(SymbolLiteral)
    end' \
  '      return forwarded(flags, rec, method, args, named_args, block) if false
    end' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "each piece of a verbatim text is a line" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      if written.is_a?(Expressions)
        written.expressions.each { |piece| piece.to_s(@str) }' \
  '      if false && written.is_a?(Expressions)
        written.expressions.each { |piece| piece.to_s(@str) }' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "the id of a call keeps its named arguments" \
  "$REPO/src/compiler/macros/strings.iyi" \
  '    elsif node.is_a?(Call) && node.obj.nil? && node.block.nil? && node.args.empty?' \
  '    elsif node.is_a?(Call) && node.obj.nil? && node.block.nil? && node.args.empty? && node.named_args.nil?' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "an instance written in macro code is its generic" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '      facts.instance_of = -> : ASTNode? { node }' \
  '' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "the splat of an instance written in macro code holds its first argument" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '    if first && written.size >= first + after' \
  '    if false && first && written.size >= first + after' \
  -- check_port_fn typing_port macro_arguments
mutate_compiler_source "a call of ::name takes the class's macro" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    return @program.lookup_call_macro?(call) if call.global && self != @program' \
  '' \
  -- check_port_fn typing_port macro_lookup
mutate_compiler_source "a type's body looks its macros up as a def does" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '    found = in_body && self != @program ? lookup_path_macro_in_scope?(call) : lookup_scope_macro?(call)' \
  '    found = lookup_scope_macro?(call)' \
  -- check_port_fn typing_port macro_lookup
mutate_compiler_source "a macro's parameters are locals of what follows it" \
  "$REPO/src/compiler/syntax/parser.iyi" \
  '    with_isolated_var_scope { parse_macro_def }' \
  '    parse_macro_def' \
  -- check_port_fn typing_port macro_lookup
mutate_compiler_source "the class of a generic's instance is a subclass of the generic's class to a macro" \
  "$REPO/src/compiler/types/types.iyi" \
  '    @parents[0].macro_ancestry' \
  '    @parents' \
  -- check_port_fn typing_port macro_lookup
mutate_compiler_source "the names of an alias are read where the macro stands" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  '          node.written = closed.close(value.node)' \
  '          node.written = value.node' \
  -- check_port_fn typing_port macro_lookup
mutate_compiler_source "a class with subclasses answers a macro as the class itself" \
  "$REPO/src/compiler/semantic/macro_bindings.iyi" \
  '      MacroTypeLinks.virtual(owner, facts)' \
  '      nil' \
  -- check_port_fn typing_port macro_lookup
mutate_compiler_source "a parameter's default stays as it was written" \
  "$REPO/src/compiler/syntax/transformer.iyi" \
  '    args.each { |arg| arg.transform(self) }' \
  '' \
  -- check_port_fn typing_port default_values
mutate_compiler_source "the expressions of a typeof among type arguments stay as they were written" \
  "$REPO/src/compiler/syntax/transformer.iyi" \
  '    transform_many(node.type_vars)' \
  '' \
  -- check_port_fn typing_port default_values
mutate_compiler_source "a yield in a parameter's default takes no block" \
  "$REPO/src/compiler/semantic/top_level.iyi" \
  $'    definition.args.each { |arg| arg.accept(finder) }\n    body.accept(finder)' \
  '    body.accept(finder)' \
  -- check_port_fn typing_port default_values
mutate_compiler_source "a block given between brackets is dropped" \
  "$REPO/src/compiler/syntax/parser.iyi" \
  '                Call.new(res, method_name, call_args.args || [] of ASTNode, call_args.block, call_args.block_arg, call_args.named_args).at(location)' \
  '                Call.new(res, method_name, call_args.args || [] of ASTNode, nil, nil, call_args.named_args).at(location)' \
  -- check_port_fn typing_port written_forms
mutate_compiler_source "the letter a heredoc is named after ends it inside a macro" \
  "$REPO/src/compiler/syntax/token.iyi" \
  '    @kind == DelimiterKind::HEREDOC ? nil : @the_end.byte_at(0).unsafe_chr' \
  '    @the_end.byte_at(0).unsafe_chr' \
  -- check_port_fn typing_port written_forms
mutate_compiler_source "a macro sees a yield without its parentheses" \
  "$REPO/src/compiler/syntax/parser.iyi" \
  '    Yield.new(exps, scope, !call_args.nil? && call_args.has_parentheses)' \
  '    Yield.new(exps, scope)' \
  -- check_port_fn typing_port written_forms
mutate_compiler_source "{{*args}} writes the name, not the arguments" \
  "$REPO/src/compiler/macros/interpreter.iyi" \
  '    return written_splat(node, node.exp, "splat", "") if node.is_a?(Splat)' \
  '    return node if node.is_a?(Splat)' \
  -- check_port_fn typing_port written_forms

# The refusal of an explicit raise: renaming the raise makes the refused message
# change, so the refusal check must notice.
prove_mutation "explicit raise refusal names the wrong method" \
  "$REPO/bench/fixtures/compile_raise_norescue.iyi" \
  'raise E.new' \
  'raisx E.new' \
  -- check_refusal "$REPO/bench/fixtures/compile_raise_norescue.iyi" || status=1

# A stdout difference must fail the stdout parity. The shipped compiler's stdout
# for the unmutated fixture is the oracle; the mutation prints a different letter.
prove_mutation "a stdout difference fails the stdout parity check" \
  "$REPO/bench/fixtures/compile_stdout.iyi" \
  'LibC.putchar(107)' \
  'LibC.putchar(108)' \
  -- check_stdout_parity "$REPO/bench/fixtures/compile_stdout.iyi" "$WORK/oracle_stdout.txt" || status=1
else
  echo "  FAIL: mutation proofs require their clean baselines"
  status=1
fi
echo
if [ "$status" -eq 0 ]; then
  echo "ALL SELFHOST COMPILE CHECKS PASSED!"
else
  echo "SOME SELFHOST COMPILE CHECKS FAILED"
  exit 1
fi
